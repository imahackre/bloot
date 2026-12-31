#!/bin/sh
# Optional privileged Layer 3 test script: exercises RAM-backed kernel SCSI
# emulation (`scsi_debug`) to verify `/dev/sdX1` and `/dev/sdX2` partition naming
# and ext4/FAT32 integrity without touching any physical disk.
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo: sudo $0 [path-to-bloot-binary]" >&2
  exit 1
fi

BLOOT_BIN="${1:-./bloot}"
if [ ! -x "$BLOOT_BIN" ]; then
  echo "Executable bloot binary not found at: $BLOOT_BIN" >&2
  echo "Build it first with: BLOOD_CPU=generic blood build --release bloot.main -o ./bloot" >&2
  exit 1
fi

MOD_LOADED=0
cleanup() {
  if [ "$MOD_LOADED" -eq 1 ]; then
    modprobe -r scsi_debug 2>/dev/null || true
  fi
}
trap cleanup EXIT

if lsmod | grep -q '^scsi_debug '; then
  echo "scsi_debug is already loaded; unload it first before running this test." >&2
  exit 1
fi

# 2560 MiB virtual RAM-backed disk (exceeds bloot's 2 GB minimum USB threshold)
modprobe scsi_debug dev_size_mb=2560 sector_size=512
MOD_LOADED=1
udevadm settle || true
sleep 1

SD_NAME=""
for sysdev in /sys/block/sd*; do
  [ -e "$sysdev/device/model" ] || continue
  MODEL=$(tr -d ' \n' < "$sysdev/device/model")
  case "$MODEL" in
    *scsi_debug*)
      SD_NAME=$(basename "$sysdev")
      break
      ;;
  esac
done

if [ -z "$SD_NAME" ]; then
  echo "Could not locate scsi_debug block device under /sys/block/sd*" >&2
  exit 1
fi

SD_DEV="/dev/$SD_NAME"
echo "Found RAM-backed scsi_debug device: $SD_DEV (non-USB bus should be locked by bloot gate)"

# Verify bloot refuses non-USB SCSI disk by default (safety check)
if "$BLOOT_BIN" init "$SD_DEV" --confirm "$SD_NAME" >/dev/null 2>&1; then
  echo "FAIL: bloot unexpectedly accepted non-USB scsi_debug disk without USB bus!" >&2
  exit 1
fi
echo "OK: bloot safety gate refused non-USB scsi_debug disk $SD_DEV"

# Verify sdX1/sdX2 partition table, FAT32, and GRUB-compatible ext4 layout directly on RAM disk
sfdisk "$SD_DEV" <<EOF
label: gpt
start=2048, size=1048576, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="BLOOT_EFI"
type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="BLOOT_DATA"
EOF
udevadm settle || true
sleep 1

mkfs.vfat -F 32 -n BLOOT_EFI "${SD_DEV}1"
mkfs.ext4 -F -O '^metadata_csum_seed,^orphan_file' -L BLOOT_DATA "${SD_DEV}2"

fsck.vfat -n "${SD_DEV}1"
e2fsck -fn "${SD_DEV}2"
dumpe2fs -h "${SD_DEV}2" | grep -E 'Filesystem volume name|Filesystem features'

echo "Layer 3 scsi_debug verification passed on $SD_DEV (${SD_DEV}1 / ${SD_DEV}2)"
