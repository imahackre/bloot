# Stage 4 report

Date: 2026-12-31 UTC (`2027-01-01` `+08:00` local)
Host: Pop!_OS 24.04 LTS (`x86_64`, Linux `7.2.15-76070215-generic`)
Tools: `blood 0.0.28`, QEMU `8.2.2`, Docker `29.1.3`, `/dev/kvm` read/write as user

## Summary

Stage 4 tested `bloot` end to end without `sudo` and without touching any physical disk or USB drive. A portable `BLOOD_CPU=generic` binary ran inside a clean Ubuntu 24.04 KVM virtual machine against an emulated removable USB 3.0 drive (`/dev/sda`) alongside a VirtIO root disk (`/dev/vda`). The same VM-prepared `fake-usb.img` then booted under standard OVMF UEFI firmware and was rejected by OVMF Secure Boot.

Workspace checks after the Stage 4 code changes passed with zero warnings:

- `blood check --all-errors`: `ok: check`
- `blood lint`: `ok: 0 lint findings`
- `blood test --show-output`: `42/42` passed (`0` failed, `0` skipped, `0` refused; `sim fs fault fuzzing backup and restore` passed `8` cases)

## Code changes for Stage 4

- `core/iso.blood`: added Alpine `-virt` detection (`/boot/vmlinuz-virt`, `/boot/initramfs-virt`, `/boot/modloop-virt`) next to `-lts`.
- `core/grub.blood`: when `serial_console` is `true`, `render_grub_cfg` emits `set timeout=1` instead of `set timeout=10` and appends `console=tty0 console=ttyS0,115200` (dropping `quiet`, and dropping `quiet splash` for Ubuntu/Pop!_OS `casper` entries). `AlpineLive` entries now include `ext4` in `modules=loop,squashfs,sd-mod,usb-storage,ext4`.
- `core/iso_grub_tests.blood`: checks `-virt` profile detection and the serial-console GRUB menu output.
- `core/layer3_layer4_tests.blood`: added a separate `layer4 ovmf secure boot rejects unsigned bloot BOOTX64.EFI` test using `OVMF_CODE_4M.secboot.fd`, a writable copy of `OVMF_VARS_4M.ms.fd`, `-machine q35,smm=on`, `-global driver=cfi.pflash01,property=secure,value=on`, and `-global ICH9-LPC.disable_s3=1` under `timeout 10`. Splitting it from the standard OVMF boot test keeps each test under Blood's 30-second per-test limit.

## Portable build and clean VM image

`scripts/layer4_kvm_rehearsal.sh` built `bloot.main` with `BLOOD_CPU=generic blood build --release bloot.main -o <workdir>/bloot-portable`. `ldd` reported only three entries:

- `linux-vdso.so.1`
- `libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6`
- `/lib64/ld-linux-x86-64.so.2`

No `wgpu`, Wayland, XCB, HarfBuzz, or FreeType libraries were linked.

The script downloaded and verified `alpine-virt-3.21.10-x86_64.iso` (`67108864` bytes, SHA-256 `9b9b28535526b1972eb1e961a36203db3c011855801b93538ad721ee28a3123f`) in `/tmp/bloot-stage4-cache/`. It then built Docker image `bloot-layer4-vm:24.04` from `ubuntu:24.04` with `linux-image-generic` (`6.8.0-163-generic`), `initramfs-tools`, `udev`, `kmod`, `util-linux`, `fdisk`, `parted`, `mount`, `e2fsprogs`, `dosfstools`, `grub-efi-amd64-bin`, `grub-common`, `xorriso`, `gnupg`, `age`, `zstd`, `tar`, `python3`, and `sysvinit-utils`, plus `/usr/local/bin/bloot`, `/opt/alpine.iso`, and `/sbin/bloot-rehearsal`, and exported a 2 GiB ext4 `target-os.img`.

## KVM rehearsal 1: USB init, backup, verify, restore, and fallback

QEMU ran `target-os.img` on VirtIO (`/dev/vda`) and a 3 GiB sparse `fake-usb.img` behind `qemu-xhci` and `usb-storage,drive=usb0,removable=on` (`/dev/sda`) with `-enable-kvm -cpu host -machine q35 -m 2G -smp 2`. The rehearsal emitted `BLOOT_LAYER4_VM_REHEARSAL_PASS` and checked each step inside the guest:

1. Environment check: no `blood` compiler and no `libwgpu_native` library existed in the VM rootfs.
2. USB safety gate (zero bypass flags): `bloot devices` marked `/dev/vda` as `LOCKED` and `/dev/sda` as `ELIGIBLE`. Production `bloot init` refused `/dev/vda` and refused `--confirm wrong`, initialized `/dev/sda` with `--confirm sda --serial`, and then refused partition `/dev/sda1`.
3. Partition and filesystem checks: `sfdisk --dump /dev/sda` reported `BLOOT_EFI` (`start=2048`, `size=1048576`) and `BLOOT_DATA` (`start=1050624`, `size=5238784`). `fsck.vfat -n /dev/sda1` reported `7 files, 267/130808 clusters`. `e2fsck -fn /dev/sda2` reported `13/163840 files (0.0% non-contiguous), 28598/654848 blocks`. `dumpe2fs -h /dev/sda2` confirmed `BLOOT_DATA` without `metadata_csum_seed` or `orphan_file`.
4. Source home and backup: `/home/source_user` contained 17 tracked entries (8 regular files, 7 directories, and 2 symlinks, including UTF-8 quotes and accents, `.ssh` at `0700` with `id_ed25519` at `0600`, `bin/tool.sh` at `0755`, `readonly.txt` at `0444`, a valid symlink, and a broken symlink), plus a FIFO and excluded `.cache` and `node_modules` trees. `bloot backup` wrote `/mnt/data/bloot/backup.tar.zst.gpg` (`791` bytes, SHA-256 `b2a73a18655ec474da3531f9a0f9251bcf1a4b2f1fffcd157626d9bd5fa2f926`), `manifest.txt`, and `EMERGENCY-RESTORE.sh` (`8` files, `7` directories, `2` symlinks, `200` bytes).
5. ISO add and cold-remount verify: `bloot add-iso` copied `/opt/alpine.iso` to `/mnt/data/isos/alpine.iso` (`67108864` bytes, SHA-256 `9b9b28535526b1972eb1e961a36203db3c011855801b93538ad721ee28a3123f`), detected `IsoBootProfile.AlpineLive { kernel: /boot/vmlinuz-virt, initrd: /boot/initramfs-virt, modloop: /boot/modloop-virt }`, and updated `/mnt/efi/boot/grub/grub.cfg`. After unmounting and remounting `/dev/sda2`, `/mnt/data/bloot/bloot verify` passed with the same SHA-256 and entry counts.
6. Fresh-OS restore and double-restore: `/home/fresh_user` started with a conflicting `.bashrc` (`FRESH_OS_DEFAULT_BASHRC`) and an unrelated `.profile` (`FRESH_OS_DEFAULT_PROFILE`). `restore --dry-run` planned 1 conflict and left `/home/fresh_user` unchanged. The first `--apply` restored 17/17 entries matching `/tmp/source-truth.tsv` (SHA-256, mode, size, and symlink targets), moved `.bashrc` to `/home/fresh_user/bloodboot-replaced/2026-12-31T17-57-10.170522237Z`, and kept `.profile` untouched (`SSH/mode hardenings: 0` because modes already met `0700`/`0600`). A second `--apply` moved 10 existing entries (8 files and 2 symlinks) to `/home/fresh_user/bloodboot-replaced/2026-12-31T17-57-15.863560029Z` and left all 17 entries matching the truth file.
7. Emergency fallback: running the unmodified `/mnt/data/bloot/EMERGENCY-RESTORE.sh /home/emergency_user` with a temporary loopback `GNUPGHOME` decrypted the AES256.CFB archive via `gpg | zstd | tar` without invoking `bloot` and restored all 17 entries matching `/tmp/source-truth.tsv`.

## KVM rehearsal 2: standard OVMF UEFI boot of Alpine ISO

QEMU booted the VM-prepared `fake-usb.img` under `/usr/share/OVMF/OVMF_CODE_4M.fd` and a writable copy of `/usr/share/OVMF/OVMF_VARS_4M.fd` (`-enable-kvm -cpu host -machine q35 -m 1G -smp 2`). `GNU GRUB version 2.12` displayed `Boot alpine.iso (Alpine Linux)` with a 1-second timeout, loaded the initrd through the EFI stub, and booted the Alpine kernel:

```text
EFI stub: Loaded initrd from LINUX_EFI_INITRD_MEDIA_GUID device path
[    0.000000] Linux version 6.12.115-0-virt (buildozer@build-3-21-x86_64) (gcc (Alpine 14.2.0) 14.2.0, GNU ld (GNU Binutils) 2.43.1) #1-Alpine SMP PREEMPT_DYNAMIC 2026-11-01 15:08:12
[    0.354460] Unpacking initramfs...
[    0.832036] Alpine Init 3.11.1-r0
initramfs emergency recovery shell launched. Type 'exit' to continue boot
```

The UEFI chain (`OVMF -> BOOTX64.EFI -> grub.cfg -> loopback -> kernel -> Alpine Init`) succeeded. Reaching the full Alpine userspace from a loopback ISO stored on ext4 still stops at the initramfs recovery shell because `core/grub.blood` does not pass an Alpine ISO location (`modloop`/`apks` extraction or an `iso-scan` path).

## KVM rehearsal 3: OVMF Secure Boot refusal

QEMU booted the same `fake-usb.img` under `/usr/share/OVMF/OVMF_CODE_4M.secboot.fd` and a writable copy of `/usr/share/OVMF/OVMF_VARS_4M.ms.fd`. Secure Boot blocked the unsigned `BOOTX64.EFI`, and `Linux version` never appeared in the serial log:

```text
BdsDxe: loading Boot0001 "UEFI QEMU QEMU USB HARDDRIVE 1-0000:00:03.0-1" from PciRoot(0x0)/Pci(0x3,0x0)/USB(0x0,0x0)
BdsDxe: failed to load Boot0001 "UEFI QEMU QEMU USB HARDDRIVE 1-0000:00:03.0-1" from PciRoot(0x0)/Pci(0x3,0x0)/USB(0x0,0x0): Access Denied
```

Users still need to disable Secure Boot in firmware settings before booting a `bloot` USB stick.

## Harness fixes found during Stage 4

Three script issues showed up before Rehearsal 1 passed:

- Under a non-TTY subshell, `-nographic -serial stdio` redirected to a file produced 0-byte serial logs. Switching all three QEMU calls to `-display none -monitor none -serial "file:<log>"` captured serial output immediately.
- Docker exported `target-os.img` owned by `root` with mode `0644`, which blocked unprivileged QEMU from opening it read-write; adding `chmod 0666 /out/target-os.img` fixed that.
- `/sbin/bloot-rehearsal` initially failed when `/sys` was already mounted and later hit `BlootError.ToolMissing { tool: sfdisk }`. Guarding `/proc`, `/sys`, `/dev`, `/run`, and `/tmp` with `mountpoint -q`, adding `fdisk` (`sfdisk`) and `parted` (`partprobe`) to the Docker image, and switching to `#!/bin/bash` with `sysrq` poweroff completed the run.

## Optional privileged Layer 3 host scripts

Two new root-only scripts were added next to `scripts/layer3_sudo_loopback.sh`. All three passed `sh -n` and were not run with `sudo` during this session:

- `scripts/layer3_sudo_loopback.sh`: Stage 2 `losetup -P` loopback partitioning check.
- `scripts/layer3_sudo_scsi_debug.sh`: loads a 2560 MiB RAM-backed non-USB `scsi_debug` disk, checks that `bloot init` refuses it, and validates GPT/`BLOOT_EFI`/`BLOOT_DATA` with `sfdisk`, `fsck.vfat`, `e2fsck`, and `dumpe2fs`.
- `scripts/layer3_sudo_dm_faults.sh`: wraps a 128 MiB loopback image in `dm-flakey` (error target mid-backup EIO test), `dm-delay` (45 ms write latency), and a 1-byte archive flip check after cold read-only remount.

## Remaining work for Stage 5

Real USB controllers, slow NAND writes, `f3probe` capacity checks, live desktop ISO booting on hardware (Ubuntu, Pop!_OS, Fedora, Arch), and a physical canary backup/replug/verify/restore run remain untested in this virtual suite. Alpine loopback booting also needs extracted `apks`/`modloop` handling (or a non-Alpine live ISO) if full Alpine userspace boot is wanted later.
