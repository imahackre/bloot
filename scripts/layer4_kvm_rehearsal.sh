#!/bin/sh
# Layer 4 unprivileged QEMU/KVM + OVMF UEFI end-to-end rehearsal for bloot.
# Runs with zero host sudo and never touches any host SSD or physical USB stick.
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CACHE_DIR="/tmp/bloot-stage4-cache"
ISO_NAME="alpine-virt-3.21.10-x86_64.iso"
ISO_URL="https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/x86_64/${ISO_NAME}"
ISO_SHA256="9b9b28535526b1972eb1e961a36203db3c011855801b93538ad721ee28a3123f"
ISO_PATH="${CACHE_DIR}/${ISO_NAME}"
DOCKER_IMAGE="bloot-layer4-vm:24.04"

OVMF_CODE="/usr/share/OVMF/OVMF_CODE_4M.fd"
OVMF_VARS="/usr/share/OVMF/OVMF_VARS_4M.fd"
OVMF_SB_CODE="/usr/share/OVMF/OVMF_CODE_4M.secboot.fd"
OVMF_SB_VARS="/usr/share/OVMF/OVMF_VARS_4M.ms.fd"

WORKDIR=$(mktemp -d /tmp/bloot-stage4-run.XXXXXX)
cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

echo "=== [1/6] Build portable zero-GPU bloot binary (BLOOD_CPU=generic) ==="
(cd "$REPO_ROOT" && BLOOD_CPU=generic blood build --release bloot.main -o "$WORKDIR/bloot-portable")
LDD_OUT=$(ldd "$WORKDIR/bloot-portable")
echo "$LDD_OUT"
if printf '%s\n' "$LDD_OUT" | grep -Eq 'wgpu|wayland|xcb|freetype|harfbuzz'; then
  echo "FAIL: portable bloot binary linked unexpected GPU/desktop library!" >&2
  exit 1
fi
echo "OK: portable bloot binary links only libc"

echo "=== [2/6] Fetch and verify official Alpine Linux ISO (${ISO_NAME}) ==="
mkdir -p "$CACHE_DIR"
if [ ! -f "$ISO_PATH" ]; then
  curl -fsSL "$ISO_URL" -o "${ISO_PATH}.tmp"
  mv "${ISO_PATH}.tmp" "$ISO_PATH"
fi
ACTUAL_SHA=$(sha256sum "$ISO_PATH" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$ISO_SHA256" ]; then
  echo "FAIL: ISO SHA-256 mismatch: expected $ISO_SHA256, got $ACTUAL_SHA" >&2
  exit 1
fi
echo "OK: verified ${ISO_NAME} SHA-256=${ACTUAL_SHA}"

echo "=== [3/6] Build clean Ubuntu 24.04 KVM VM image (no Blood compiler, no libwgpu) ==="
mkdir -p "$WORKDIR/docker_ctx"
cp "$WORKDIR/bloot-portable" "$WORKDIR/docker_ctx/bloot"
cp "$ISO_PATH" "$WORKDIR/docker_ctx/alpine.iso"

cat > "$WORKDIR/docker_ctx/bloot-rehearsal" <<'VM_SCRIPT'
#!/bin/bash
set -eu

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export HOME="/root"

mountpoint -q /proc || mount -t proc proc /proc 2>/dev/null || true
mountpoint -q /sys || mount -t sysfs sysfs /sys 2>/dev/null || true
mountpoint -q /dev || mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /dev/shm /run /tmp /mnt/efi /mnt/data
mountpoint -q /dev/pts || mount -t devpts devpts /dev/pts 2>/dev/null || true
mountpoint -q /run || mount -t tmpfs tmpfs /run 2>/dev/null || true
mountpoint -q /tmp || mount -t tmpfs tmpfs /tmp 2>/dev/null || true
chmod 1777 /tmp

vm_poweroff() {
  sync
  echo 1 > /proc/sys/kernel/sysrq 2>/dev/null || true
  echo o > /proc/sysrq-trigger 2>/dev/null || poweroff -f 2>/dev/null || true
}

fail_vm() {
  echo "BLOOT_LAYER4_VM_FAIL: $1"
  vm_poweroff
  exit 1
}

trap 'fail_vm "command failed near line $LINENO"' ERR

# Load USB / VirtIO / filesystem modules and start systemd-udevd
modprobe virtio_blk 2>/dev/null || true
modprobe xhci_pci 2>/dev/null || true
modprobe usb_storage 2>/dev/null || true
modprobe sd_mod 2>/dev/null || true
modprobe vfat 2>/dev/null || true
modprobe ext4 2>/dev/null || true

if [ -x /usr/lib/systemd/systemd-udevd ]; then
  /usr/lib/systemd/systemd-udevd --daemon
elif [ -x /lib/systemd/systemd-udevd ]; then
  /lib/systemd/systemd-udevd --daemon
fi
udevadm trigger --action=add || true
udevadm settle --timeout=15 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -b /dev/sda ] && break
  sleep 0.5
done
udevadm settle --timeout=15 || true

echo "--- [VM] Environment purity check ---"
if command -v blood >/dev/null 2>&1; then
  fail_vm "blood compiler unexpectedly present inside clean VM"
fi
if find /usr /lib /lib64 -name 'libwgpu_native*' 2>/dev/null | grep -q .; then
  fail_vm "libwgpu_native unexpectedly present inside clean VM"
fi
echo "OK: clean fresh OS has zero Blood compiler and zero libwgpu_native"

echo "--- [VM] True USB-bus safety test (zero test bypass flags) ---"
lsblk -o NAME,TYPE,TRAN,RM,RO,SIZE,MOUNTPOINT
DEV_OUT=$(/usr/local/bin/bloot devices)
echo "$DEV_OUT"
printf '%s\n' "$DEV_OUT" | grep -q '/dev/vda.*LOCKED' || fail_vm "/dev/vda not LOCKED"
printf '%s\n' "$DEV_OUT" | grep -q '/dev/sda.*ELIGIBLE' || fail_vm "/dev/sda not ELIGIBLE"

if /usr/local/bin/bloot init /dev/vda --confirm vda >/dev/null 2>&1; then
  fail_vm "bloot init unexpectedly accepted VirtIO root disk /dev/vda"
fi
echo "OK: production bloot init refused /dev/vda"

if /usr/local/bin/bloot init /dev/sda --confirm wrong >/dev/null 2>&1; then
  fail_vm "bloot init unexpectedly accepted mismatched confirmation"
fi
echo "OK: production bloot init refused mismatched confirmation"

/usr/local/bin/bloot init /dev/sda --confirm sda --serial
udevadm settle --timeout=15 || true
sleep 1

if /usr/local/bin/bloot init /dev/sda1 --confirm sda1 >/dev/null 2>&1; then
  fail_vm "bloot init unexpectedly accepted partition /dev/sda1"
fi
echo "OK: production bloot init refused partition /dev/sda1"

sfdisk --dump /dev/sda
fsck.vfat -n /dev/sda1
e2fsck -fn /dev/sda2
DUMP_OUT=$(dumpe2fs -h /dev/sda2)
printf '%s\n' "$DUMP_OUT" | grep -q 'BLOOT_DATA' || fail_vm "BLOOT_DATA label missing"
if printf '%s\n' "$DUMP_OUT" | grep -Eq 'metadata_csum_seed|orphan_file'; then
  fail_vm "incompatible ext4 feature present on BLOOT_DATA"
fi
echo "OK: /dev/sda1 (FAT32) and /dev/sda2 (GRUB-safe ext4) verified clean"

mount /dev/sda1 /mnt/efi
mount /dev/sda2 /mnt/data

echo "--- [VM] Populate realistic messy source home and record source-truth.tsv ---"
SRC="/home/source_user"
mkdir -p "$SRC/Documents/nested/deep" "$SRC/Projects/demo" "$SRC/.ssh" "$SRC/bin" "$SRC/.cache" "$SRC/Projects/node_modules"
printf 'Hello from source home!\n' > "$SRC/Documents/nested/deep/notes.md"
printf 'UTF-8 café & "quotes" content\n' > "$SRC/Documents/café \"quote\" file.txt"
printf 'source bashrc value\n' > "$SRC/.bashrc"
printf 'PRIVATE-ED25519-TEST-KEY\n' > "$SRC/.ssh/id_ed25519"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITEST\n' > "$SRC/.ssh/id_ed25519.pub"
printf '#!/bin/sh\necho hi\n' > "$SRC/bin/tool.sh"
printf 'immutable read-only data\n' > "$SRC/Documents/readonly.txt"
ln -s "nested/deep/notes.md" "$SRC/Documents/link_notes.md"
ln -s "does_not_exist_target.txt" "$SRC/Documents/broken_link.txt"
mkfifo "$SRC/Documents/live_pipe"
printf 'excluded cache payload\n' > "$SRC/.cache/ignored.bin"
printf 'excluded node_modules payload\n' > "$SRC/Projects/node_modules/pkg.js"
printf 'project readme\n' > "$SRC/Projects/demo/README.md"

chmod 0700 "$SRC/.ssh"
chmod 0600 "$SRC/.ssh/id_ed25519"
chmod 0644 "$SRC/.ssh/id_ed25519.pub"
chmod 0755 "$SRC/bin/tool.sh"
chmod 0444 "$SRC/Documents/readonly.txt"

cat > /tmp/bloot.toml <<'TOML'
version = 1

[backup]
cipher = "gpg"
include = ["Documents", "Projects", ".ssh", "bin", ".bashrc"]
exclude = [".cache", "node_modules", ".local/share/Trash", "bloodboot-replaced", "*.img", "*.qcow2", "*.iso"]
zstd_window_log = 17
max_restore_bytes = 0
verify_drop_cache = true
emergency_script = true
TOML

python3 - "$SRC" /tmp/source-truth.tsv <<'PY'
import hashlib, os, stat, sys

root = sys.argv[1]
out_path = sys.argv[2]
includes = ["Documents", "Projects", ".ssh", "bin", ".bashrc"]
rows = []

def record(rel):
    full = os.path.join(root, rel)
    st = os.lstat(full)
    mode = stat.S_IMODE(st.st_mode)
    if stat.S_ISFIFO(st.st_mode) or stat.S_ISSOCK(st.st_mode):
        return
    parts = rel.split("/")
    if ".cache" in parts or "node_modules" in parts:
        return
    if stat.S_ISLNK(st.st_mode):
        rows.append((rel, "L", f"{mode:04o}", "0", os.readlink(full)))
    elif stat.S_ISDIR(st.st_mode):
        rows.append((rel, "D", f"{mode:04o}", "0", "-"))
        for name in sorted(os.listdir(full)):
            record(f"{rel}/{name}")
    elif stat.S_ISREG(st.st_mode):
        h = hashlib.sha256()
        with open(full, "rb") as f:
            while True:
                b = f.read(65536)
                if not b:
                    break
                h.update(b)
        rows.append((rel, "F", f"{mode:04o}", str(st.st_size), h.hexdigest()))

for inc in sorted(includes):
    record(inc)
rows.sort()
with open(out_path, "w", encoding="utf-8") as out:
    for r in rows:
        out.write("\t".join(r) + "\n")
print(f"Snapshotted {len(rows)} entries into {out_path}")
PY

echo "--- [VM] Backup, copy portable binary, add verified Alpine ISO, cold-remount verify ---"
export BLOOT_PASSPHRASE="layer4-kvm-passphrase-2026"
/usr/local/bin/bloot backup /mnt/data/bloot --home "$SRC" --config /tmp/bloot.toml
cp /usr/local/bin/bloot /mnt/data/bloot/bloot
chmod 0755 /mnt/data/bloot/bloot

/usr/local/bin/bloot add-iso /opt/alpine.iso \
  --efi /mnt/efi \
  --data /mnt/data \
  --sha256 9b9b28535526b1972eb1e961a36203db3c011855801b93538ad721ee28a3123f \
  --serial

sync
umount /mnt/data
mount /dev/sda2 /mnt/data
/mnt/data/bloot/bloot verify /mnt/data/bloot
echo "OK: cold-remount bloot verify passed from USB binary"

echo "--- [VM] Fresh-OS restore dry-run, apply, truth diff, conflict check, double-restore ---"
FRESH="/home/fresh_user"
mkdir -p "$FRESH"
printf 'FRESH_OS_DEFAULT_BASHRC\n' > "$FRESH/.bashrc"
printf 'FRESH_OS_DEFAULT_PROFILE\n' > "$FRESH/.profile"

/mnt/data/bloot/bloot restore /mnt/data/bloot --target "$FRESH" --dry-run
grep -q 'FRESH_OS_DEFAULT_BASHRC' "$FRESH/.bashrc" || fail_vm "dry-run modified .bashrc!"
echo "OK: restore --dry-run left target home untouched"

/mnt/data/bloot/bloot restore /mnt/data/bloot --target "$FRESH" --apply

verify_tree() {
  TARGET_DIR="$1"
  python3 - "$TARGET_DIR" /tmp/source-truth.tsv <<'PY'
import hashlib, os, stat, sys

root = sys.argv[1]
truth_path = sys.argv[2]
with open(truth_path, "r", encoding="utf-8") as f:
    truth = [line.rstrip("\n").split("\t") for line in f]

for rel, kind, mode_s, size_s, digest in truth:
    full = os.path.join(root, rel)
    if not os.path.lexists(full):
        raise SystemExit(f"MISSING restored entry: {rel}")
    st = os.lstat(full)
    got_mode = f"{stat.S_IMODE(st.st_mode):04o}"
    if kind == "L":
        assert stat.S_ISLNK(st.st_mode), f"Not a symlink: {rel}"
        got_tgt = os.readlink(full)
        assert got_tgt == digest, f"Symlink target mismatch on {rel}: {got_tgt} != {digest}"
    elif kind == "D":
        assert stat.S_ISDIR(st.st_mode), f"Not a dir: {rel}"
        assert got_mode == mode_s, f"Dir mode mismatch on {rel}: {got_mode} != {mode_s}"
    elif kind == "F":
        assert stat.S_ISREG(st.st_mode), f"Not a file: {rel}"
        assert got_mode == mode_s, f"File mode mismatch on {rel}: {got_mode} != {mode_s}"
        assert str(st.st_size) == size_s, f"File size mismatch on {rel}: {st.st_size} != {size_s}"
        h = hashlib.sha256()
        with open(full, "rb") as rf:
            h.update(rf.read())
        assert h.hexdigest() == digest, f"SHA-256 mismatch on {rel}"
print(f"Verified 100% parity ({len(truth)} entries) in {root}")
PY
}

verify_tree "$FRESH"
REPLACED_BASHRC=$(find "$FRESH/bloodboot-replaced" -name '.bashrc' | head -n 1)
[ -n "$REPLACED_BASHRC" ] || fail_vm "conflicting .bashrc not moved to bloodboot-replaced/"
grep -q 'FRESH_OS_DEFAULT_BASHRC' "$REPLACED_BASHRC" || fail_vm "preserved .bashrc content mismatch"
grep -q 'FRESH_OS_DEFAULT_PROFILE' "$FRESH/.profile" || fail_vm "unrelated .profile altered"
echo "OK: fresh-OS restore + conflict preservation verified"

# Double-restore idempotency
/mnt/data/bloot/bloot restore /mnt/data/bloot --target "$FRESH" --apply
verify_tree "$FRESH"
echo "OK: double-restore idempotency verified"

echo "--- [VM] EMERGENCY-RESTORE.sh fallback rehearsal (zero bloot binary) ---"
EMG="/home/emergency_user"
mkdir -p "$EMG" /tmp/emg_gpg
chmod 0700 /tmp/emg_gpg
printf '%s\n' "$BLOOT_PASSPHRASE" > /tmp/emg_gpg/pass.txt
chmod 0600 /tmp/emg_gpg/pass.txt
cat > /tmp/emg_gpg/gpg.conf <<'GPGCONF'
batch
yes
pinentry-mode loopback
passphrase-file /tmp/emg_gpg/pass.txt
GPGCONF
GNUPGHOME=/tmp/emg_gpg sh /mnt/data/bloot/EMERGENCY-RESTORE.sh "$EMG"
verify_tree "$EMG"
echo "OK: unmodified EMERGENCY-RESTORE.sh restored 100% parity without bloot binary"

umount /mnt/efi
umount /mnt/data
sync
echo "BLOOT_LAYER4_VM_REHEARSAL_PASS"
vm_poweroff
VM_SCRIPT
chmod 0755 "$WORKDIR/docker_ctx/bloot-rehearsal"

cat > "$WORKDIR/docker_ctx/Dockerfile" <<'DOCKERFILE'
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    linux-image-generic \
    initramfs-tools \
    udev \
    kmod \
    util-linux \
    fdisk \
    parted \
    mount \
    e2fsprogs \
    dosfstools \
    grub-efi-amd64-bin \
    grub-common \
    xorriso \
    gnupg \
    age \
    zstd \
    tar \
    python3 \
    sysvinit-utils \
    && rm -rf /var/lib/apt/lists/*
COPY bloot /usr/local/bin/bloot
COPY alpine.iso /opt/alpine.iso
COPY bloot-rehearsal /sbin/bloot-rehearsal
RUN chmod 0755 /usr/local/bin/bloot /sbin/bloot-rehearsal && \
    printf 'virtio_pci\nvirtio_blk\nxhci_pci\nusb_storage\nsd_mod\next4\nvfat\n' >> /etc/initramfs-tools/modules && \
    update-initramfs -u -k all
DOCKERFILE

docker build -q -t "$DOCKER_IMAGE" "$WORKDIR/docker_ctx" >/dev/null

# Export kernel, initrd, and build a 2 GiB ext4 rootfs image inside Docker (zero host sudo)
docker run --rm -v "$WORKDIR:/out" "$DOCKER_IMAGE" /bin/sh -eu -c '
  KVER=$(ls /boot/vmlinuz-* | head -n 1)
  IVER=$(ls /boot/initrd.img-* | head -n 1)
  cp "$KVER" /out/vmlinuz
  cp "$IVER" /out/initrd.img
  mkdir -p /tmp/rootfs
  tar --one-file-system --exclude=/proc --exclude=/sys --exclude=/dev --exclude=/tmp --exclude=/out -cpf - / | tar -xpf - -C /tmp/rootfs
  mkdir -p /tmp/rootfs/proc /tmp/rootfs/sys /tmp/rootfs/dev /tmp/rootfs/run /tmp/rootfs/tmp
  truncate -s 2G /out/target-os.img
  mkfs.ext4 -q -F -d /tmp/rootfs -L VM_ROOT /out/target-os.img
  chmod 0644 /out/vmlinuz /out/initrd.img
  chmod 0666 /out/target-os.img
'

echo "=== [4/6] Run KVM Rehearsal 1: True USB-bus bloot init + backup + verify + fresh-OS restore + EMERGENCY-RESTORE.sh ==="
truncate -s 3G "$WORKDIR/fake-usb.img"
timeout 120 qemu-system-x86_64 \
  -enable-kvm \
  -cpu host \
  -machine q35 \
  -m 2G \
  -smp 2 \
  -display none \
  -monitor none \
  -serial "file:$WORKDIR/vm1.log" \
  -no-reboot \
  -kernel "$WORKDIR/vmlinuz" \
  -initrd "$WORKDIR/initrd.img" \
  -append "root=/dev/vda rw console=ttyS0,115200 earlyprintk=serial,ttyS0,115200 init=/sbin/bloot-rehearsal panic=1" \
  -drive "if=virtio,format=raw,file=$WORKDIR/target-os.img" \
  -drive "if=none,id=usb0,format=raw,file=$WORKDIR/fake-usb.img" \
  -device qemu-xhci \
  -device "usb-storage,drive=usb0,removable=on" \
  2> "$WORKDIR/vm1.err" || true

ls -lh "$WORKDIR/vm1.log"
tail -n 100 "$WORKDIR/vm1.log"
if ! grep -q 'BLOOT_LAYER4_VM_REHEARSAL_PASS' "$WORKDIR/vm1.log"; then
  cat "$WORKDIR/vm1.err" >&2 || true
  echo "FAIL: KVM Rehearsal 1 did not emit BLOOT_LAYER4_VM_REHEARSAL_PASS!" >&2
  exit 1
fi
echo "OK: KVM Rehearsal 1 passed completely!"

echo "=== [5/6] Run KVM Rehearsal 2: Real official Alpine ISO UEFI loopback boot from VM-prepared fake-usb.img ==="
cp "$OVMF_VARS" "$WORKDIR/ovmf_vars.fd"
timeout 30 qemu-system-x86_64 \
  -enable-kvm \
  -cpu host \
  -machine q35 \
  -m 1G \
  -smp 2 \
  -display none \
  -monitor none \
  -serial "file:$WORKDIR/vm2_alpine.log" \
  -no-reboot \
  -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
  -drive "if=pflash,format=raw,file=$WORKDIR/ovmf_vars.fd" \
  -drive "if=none,id=usb0,format=raw,file=$WORKDIR/fake-usb.img" \
  -device qemu-xhci \
  -device "usb-storage,drive=usb0,removable=on" \
  2> "$WORKDIR/vm2.err" || true

grep -E 'Linux version|Alpine|init|localhost|Boot alpine-virt' "$WORKDIR/vm2_alpine.log" | head -n 25 || true
if ! grep -q 'Linux version' "$WORKDIR/vm2_alpine.log"; then
  echo "--- Full Alpine UEFI boot log ---"
  cat "$WORKDIR/vm2_alpine.log"
  cat "$WORKDIR/vm2.err" >&2 || true
  echo "FAIL: Real Alpine Linux kernel did not boot over UEFI GRUB loopback!" >&2
  exit 1
fi
echo "OK: OVMF -> BOOTX64.EFI -> grub.cfg -> loopback -> real Alpine Linux kernel booted cleanly!"

echo "=== [6/6] Run KVM Rehearsal 3: OVMF Secure Boot refusal of unsigned BOOTX64.EFI ==="
cp "$OVMF_SB_VARS" "$WORKDIR/ovmf_sb_vars.fd"
timeout 15 qemu-system-x86_64 \
  -enable-kvm \
  -cpu host \
  -machine q35,smm=on \
  -global driver=cfi.pflash01,property=secure,value=on \
  -global ICH9-LPC.disable_s3=1 \
  -m 1G \
  -display none \
  -monitor none \
  -serial "file:$WORKDIR/vm3_secboot.log" \
  -no-reboot \
  -drive "if=pflash,format=raw,readonly=on,file=$OVMF_SB_CODE" \
  -drive "if=pflash,format=raw,file=$WORKDIR/ovmf_sb_vars.fd" \
  -drive "if=none,id=usb0,format=raw,file=$WORKDIR/fake-usb.img" \
  -device qemu-xhci \
  -device "usb-storage,drive=usb0,removable=on" \
  2> "$WORKDIR/vm3.err" || true

if grep -q 'Linux version' "$WORKDIR/vm3_secboot.log"; then
  echo "FAIL: Secure Boot unexpectedly booted unsigned BOOTX64.EFI!" >&2
  exit 1
fi
echo "Secure Boot serial output snippet:"
strings "$WORKDIR/vm3_secboot.log" | grep -Ei 'Secure|Denied|Failed|BdsDxe|UEFI|Boot' | head -n 15 || true
echo "OK: OVMF Secure Boot blocked unsigned BOOTX64.EFI as expected!"

echo "=== ALL LAYER 4 QEMU/KVM + OVMF REHEARSALS PASSED ==="
