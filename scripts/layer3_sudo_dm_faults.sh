#!/bin/sh
# Optional privileged Layer 3 kernel fault-injection script using device-mapper
# (`dm-flakey` and `dm-delay`) over a sparse loopback file.
# Tests mid-backup unplug I/O errors, 1-byte NAND corruption detection, and
# simulated 45 ms USB 2.0 write latency without touching any physical disk.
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

TMPDIR_DM=$(mktemp -d /tmp/bloot_l3_dm.XXXXXX)
LOOP_DEV=""
DM_NAME="bloot_l3_test_$$"
MNT="$TMPDIR_DM/mnt"

cleanup() {
  umount "$MNT" 2>/dev/null || true
  if [ -e "/dev/mapper/$DM_NAME" ]; then
    dmsetup remove --force "$DM_NAME" 2>/dev/null || true
  fi
  if [ -n "$LOOP_DEV" ]; then
    losetup -d "$LOOP_DEV" 2>/dev/null || true
  fi
  rm -rf "$TMPDIR_DM"
}
trap cleanup EXIT

mkdir -p "$MNT" "$TMPDIR_DM/src/Documents"
printf 'important user document for dm fault testing\n' > "$TMPDIR_DM/src/Documents/doc.txt"
IMG="$TMPDIR_DM/dm-backing.img"
truncate -s 128M "$IMG"
LOOP_DEV=$(losetup --find --show "$IMG")
SECTORS=$(blockdev --getsz "$LOOP_DEV")

# 1. Clean baseline via dm-flakey (up)
dmsetup create "$DM_NAME" --table "0 $SECTORS flakey $LOOP_DEV 0 60 0"
mkfs.ext4 -q -O '^metadata_csum_seed,^orphan_file' -L BLOOT_DATA "/dev/mapper/$DM_NAME"
mount "/dev/mapper/$DM_NAME" "$MNT"

export BLOOT_PASSPHRASE="dm-fault-passphrase-123"
"$BLOOT_BIN" backup "$MNT/bloot" --home "$TMPDIR_DM/src"
"$BLOOT_BIN" verify "$MNT/bloot"
echo "OK: baseline backup + verify succeeded on /dev/mapper/$DM_NAME"

# 2. Mid-backup cable yank (switch dm target to error; previous valid archive must survive)
dmsetup suspend "$DM_NAME"
dmsetup load "$DM_NAME" --table "0 $SECTORS error"
dmsetup resume "$DM_NAME"

if "$BLOOT_BIN" backup "$MNT/bloot" --home "$TMPDIR_DM/src" >/dev/null 2>&1; then
  echo "FAIL: backup unexpectedly succeeded while dm target returned EIO!" >&2
  exit 1
fi
echo "OK: backup failed cleanly under EIO unplug fault"

# Restore dm target, remount cleanly, and confirm original backup is still valid
umount "$MNT" || umount -l "$MNT" || true
dmsetup suspend "$DM_NAME"
dmsetup load "$DM_NAME" --table "0 $SECTORS flakey $LOOP_DEV 0 60 0"
dmsetup resume "$DM_NAME"
e2fsck -fy "/dev/mapper/$DM_NAME" >/dev/null 2>&1 || true
mount "/dev/mapper/$DM_NAME" "$MNT"
"$BLOOT_BIN" verify "$MNT/bloot"
echo "OK: previous valid backup survived simulated unplug without corruption"

# 3. Simulate 45 ms USB 2.0 write latency with dm-delay
umount "$MNT"
dmsetup suspend "$DM_NAME"
dmsetup load "$DM_NAME" --table "0 $SECTORS delay $LOOP_DEV 0 0 $LOOP_DEV 0 45"
dmsetup resume "$DM_NAME"
mount "/dev/mapper/$DM_NAME" "$MNT"
"$BLOOT_BIN" backup "$MNT/bloot" --home "$TMPDIR_DM/src"
"$BLOOT_BIN" verify "$MNT/bloot"
echo "OK: backup + verify succeeded cleanly under 45 ms dm-delay write latency"

# 4. Inject 1-byte NAND corruption into archive and confirm cold-remount verify catches it
python3 - "$MNT/bloot/backup.tar.zst.gpg" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r+b") as f:
    f.seek(32)
    b = f.read(1)
    f.seek(32)
    f.write(bytes([b[0] ^ 0x01]))
PY
sync
umount "$MNT"
mount -o ro "/dev/mapper/$DM_NAME" "$MNT"
if "$BLOOT_BIN" verify "$MNT/bloot" >/dev/null 2>&1; then
  echo "FAIL: verify failed to catch 1-byte NAND bit-flip!" >&2
  exit 1
fi
echo "OK: verify detected 1-byte NAND corruption after unmount/remount"
echo "Layer 3 device-mapper fault injection suite passed"
