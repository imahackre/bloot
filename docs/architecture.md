# bloot architecture and UI/UX design

This document records the system boundaries, safety invariants, ISO boot rules, and desktop interface plan for `bloot`.

## System boundaries

`bloot` runs across two different Linux environments: your current desktop where you create the USB, and a brand-new OS install where development headers, `libwgpu_native.so`, and matching `glibc` versions may not exist. To keep recovery reliable on any fresh distro, the repository splits into three layers:

1. **`bloot_core` (`core/`):** Owns scanning, config parsing (`bloot.toml`), streaming PAX tar + zstd archiving, manifest hashing, external encryption invocation (`age` or `gpg`), safe extraction with conflict preservation, USB device safety checks, and GRUB menu generation.
2. **`bloot` (`cli/`):** Portable CLI and `pkg/tui` binary built with `BLOOD_CPU=generic` and zero GPU or windowing dependencies. Copied onto `BLOOT_DATA/bloot/` beside `EMERGENCY-RESTORE.sh`, a plain shell recovery script using standard `age`/`gpg`, `zstd`, and `tar --no-same-owner -xpf -`.
3. **`bloot_gui` (`gui/`, Stage 3):** Native Wayland/X11 desktop interface using Blood `pkg/ui`, `ui.app`, and selected components copied from `withden/blood-ui` (adapted to Blood `0.0.28`). Both frontends drive the same `bloot_core` state machine.

## Archive and cryptography choices

- **Archive format:** `pkg/tar` PAX format streams files in 64 KiB chunks, supports paths longer than 100 bytes, preserves POSIX mode bits and relative symlinks (including dangling symlinks), and rejects absolute paths and parent traversal (`PathRejected`).
- **Compression:** `std.compress.zstd.Encoder` and `Decoder` stream chunks with frame checksums enabled (`checksum: true`). Stage 0 tests confirm system `zstd` and GNU `tar` unpack `bloot` archives identically, so `EMERGENCY-RESTORE.sh` always works.
- **Encryption:** Blood's `SKILL.md` states that `std.crypto` is unaudited and not for production. `bloot` delegates archive encryption to external `age` (default once installed) or `gpg --symmetric --cipher-algo AES256`, piping passphrases over stdin/fd via `std.sys.spawn_io` so secrets never appear in process `argv`.

## Safety invariants

- **Strict USB target validation (`init`):** Only whole removable USB block devices pass. Internal drives, the device backing `/`, `/home`, or swap, LUKS/LVM parents of root, single partitions (`/dev/sdb1`), and undersized drives are refused. Confirmation requires typing the exact device basename (such as `sdb`).
- **GRUB-compatible ext4 formatting:** Ubuntu and Pop!_OS 24.04 (`e2fsprogs 1.47`) enable `metadata_csum_seed` and `orphan_file` by default, which older GRUB builds can fail to mount. `bloot init` formats `BLOOT_DATA` with `mkfs.ext4 -O ^metadata_csum_seed,^orphan_file -L BLOOT_DATA` and sets `0755` directory / `0644` encrypted-archive permissions so a fresh OS user with a different UID can still read the backup.
- **Page-cache bypass during `verify`:** Calling `verify` immediately after `backup` can read cached blocks straight from RAM on Linux. `bloot` flushes with `fsync`, advises `std.sys.AccessAdvice.DontNeed`, and guides a physical unmount, unplug, and replug before marking the USB hardware-verified.
- **Atomic writes:** Archives and manifests write to `.tmp` files first, sync, and rename only after completion. Failed runs never overwrite an existing valid backup.
- **Containment during `restore`:** All extracted paths and symlink targets are validated inside `$HOME`. Files open with `O_NOFOLLOW` (`ReadWriteCreateNoFollow`), setuid/setgid bits are stripped (`mode & 0o777`), `.ssh` is locked to `0700` and private keys to `0600`, and any pre-existing file at a target path is moved into `~/bloodboot-replaced/<timestamp>/` before writing.
- **Default exclusions:** `.cache`, `node_modules`, Trash, special files (FIFOs, Unix sockets, device nodes), and large disk images (`*.img`, `*.qcow2`, `*.iso`) are excluded by default so `bloot` never stalls on a pipe or archives virtual test disks onto the USB.

## Distro-agnostic ISO boot strategy

Because the next OS is not fixed in advance, `bloot add-iso` resolves boot configuration in three steps:

1. Inspect the `.iso` for an embedded `/boot/grub/loopback.cfg` or `/boot/grub2/loopback.cfg` and delegate directly to it via GRUB `loopback`.
2. When no `loopback.cfg` is present, match against verified distro-family profiles (Ubuntu/Pop!_OS `casper` with `iso-scan/filename`, Fedora `inst.stage2`, Arch `img_dev` + `img_loop` + `archisolabel`).
3. If neither matches, refuse the `.iso` before writing or wiping anything, and report that the image is unsupported.

## Simple UI and UX design

The desktop GUI (`bloot_gui`) uses a calm desktop split shell with a 220 px left step rail (collapsing cleanly on narrow windows) and a single-focus main pane capped at 60-80 characters per line. Dark and light semantic tokens follow WCAG AA contrast (`>= 4.5:1` body text, `>= 3:1` controls), and status cues pair color with icons and plain text labels.

- **Mode 1 - Prepare USB (4 linear steps):**
  1. **Drive:** Shows detected USB drives (model, serial, size, bus) and renders internal system drives locked and unselectable. Clicking **Erase and Prepare USB** opens one modal where the red destructive button stays disabled and unbound from `Enter` until the user types the exact device basename.
  2. **Backup:** Curated home checklist (`Documents`, `Pictures`, `Projects`, `.ssh and Git`, `App Configs`, custom folders) with live size totals against a USB free-space gauge, inline passphrase + confirmation validation, determinate progress bar with middle-truncated paths, and a **Cancel** action that deletes `.tmp` files.
  3. **Add ISO:** File picker, optional SHA-256 paste comparison, detected boot profile badge (`loopback.cfg`, family profile, or unsupported stop), and remaining space check.
  4. **Verify:** Replug prompt, full decrypt-and-hash verification of `manifest.txt`, ISO checksum check, `grub.cfg` syntax check, and a non-blocking reminder to keep one encrypted copy off the USB before wiping.
- **Mode 2 - Restore (fresh OS, single screen):** Auto-detects `BLOOT_DATA/bloot/backup.tar.zst.*`, asks for the passphrase, and always displays a **Dry-Run Preview** (new files, conflicts moved to `~/bloodboot-replaced/<timestamp>/`, and `.ssh` permission fixes) before enabling **Restore Files to Home**.
- **Accessibility and input parity:** Full keyboard operation (`Tab`, arrows, `Enter`, `Esc`), visible focus rings, reduced-motion mode (`w.prefer(.Reduced)`), and identical capabilities in the `pkg/tui` fallback.
