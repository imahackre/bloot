#!/bin/sh
# Optional privileged Layer 3 test script: exercises real `sudo bloot init`
# against a sparse loopback device (`losetup -P`) and validates partitions.
# Never touches any physical disk.
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo: sudo $0 [path-to-bloot-binary]" >&2
  exit 1
fi

BLOOT_BIN="${1:-./bloot}"
if [ ! -x "$BLOOT_BIN" ]; then
  echo "Executable bloot binary not found at: $BLOOT_BIN" >&2
  echo "Build it first with: blood build bloot.main -o ./bloot" >&2
  exit 1
fi

TMPDIR_L3=$(mktemp -d /tmp/bloot_l3_loop.XXXXXX)
LOOP_DEV=""
cleanup() {
  if [ -n "$LOOP_DEV" ]; then
    losetup -d "$LOOP_DEV" 2>/dev/null || true
  fi
  rm -rf "$TMPDIR_L3"
}
trap cleanup EXIT

IMG="$TMPDIR_L3/fake-usb.img"
truncate -s 3G "$IMG"
LOOP_DEV=$(losetup -P --find --show "$IMG")
LOOP_BASE=$(basename "$LOOP_DEV")

echo "Attached sparse loopback image at $LOOP_DEV ($LOOP_BASE)"
"$BLOOT_BIN" init "$LOOP_DEV" --confirm "$LOOP_BASE" --allow-loop-device-for-test --serial

sfdisk --dump "$LOOP_DEV"
fsck.vfat -n "${LOOP_DEV}p1"
e2fsck -fn "${LOOP_DEV}p2"
dumpe2fs -h "${LOOP_DEV}p2" | bgrep 'Filesystem volume name|Filesystem features'

echo "Layer 3 loopback verification passed on $LOOP_DEV"
