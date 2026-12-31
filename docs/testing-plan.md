# bloot six-layer testing plan

Every layer below isolates a specific failure class without risking your internal SSD or physical USB stick. Move to the next layer only after the current one passes completely.

## Layer 0: Deterministic simulation, crash fuzzing, and formal verification

Runs inside `blood test` in milliseconds with zero root privileges and zero real disk writes:

1. **USB safety refusal matrix and mutation testing (`std.sys.Process.Test` + `pkg/verify`):** Feed 25+ mocked `lsblk --json` and `udevadm` payloads into the device gate (NVMe root, SATA root, partitions like `/dev/sdb1`, USB hosting `/` or `/home` or swap, LUKS/LVM parents of `/`, loop devices without the test flag, read-only media, undersized sticks, mismatched confirmation inputs). Pair `verify.ReachTracker` with `verify.breaks` mutation tests that remove each safety guard one at a time and confirm the suite catches every mutant.
2. **Power-cut and I/O fault fuzzing (`std.sim.SimHost` + `std.sim.SimFs`):** Run `backup` and `restore` under `SimFsFaults` (`eio_at`, `space` for `ENOSPC`, `read_eio_at`, `meta_eio_at`, `short_write_at`, `ordered_volatile`, `subsector_tear`) and `sim_fs_crash` using `blood test --fuzz 30s` and `--seeds 0:500`. Assert that no crash corrupts an existing backup and no crash during restore drops an existing `$HOME` file. Any failure yields a minimal `bt1_` replay token.
3. **Lifecycle model checking (`pkg/verify` `Model<S, A>`):** Explore transitions across `Uninit`, `Partitioned`, `BackedUp`, `Verified`, `IsoAdded`, `Restored`, cancels, and errors via `verify.spec(...).explore`. Prove the USB cannot reach a ready-to-wipe state after modifying backup or ISO contents without a fresh passing `verify`.
4. **Property and differential checks (`verify.property` + `verify.compare`):** Fuzz random directory trees (UTF-8 names, spaces, deep nesting, empty dirs, relative symlinks) and check both round-trip fidelity and exact byte parity with system `zstd` and GNU `tar`.

## Layer 1: Headless GUI and TUI verification

Runs without a display server on every commit:

1. **Headless layout linting (`ui.Window.headless`, `ui.FakeShell`, `ui.OutlineText`, `ui.lint_layout`):** Render every step, modal, empty state, and error banner at `640x480`, `1024x700`, `1440x900`, and 200% text scale. Fail on any text clipping, overlap, zero-area click target, or off-screen element.
2. **UI safety-lock state checks:** Dispatch synthetic clicks and keystrokes via `ui.dispatch` to verify **Erase and Prepare USB** ignores clicks until the exact device basename matches, cancels on `Esc`, and completes backup and restore by keyboard alone.
3. **Terminal escape-injection checks (`pkg/tui` + `terminal.sanitize`):** Feed filenames containing raw ANSI escape sequences into scan and restore previews and verify they are neutralized before display.

## Layer 2: Hostile archives, adversarial filesystems, and bit-flip checks

Runs in isolated `std.r#test.TempDir` trees under `/tmp`:

1. **Ten hostile tarballs against `restore`:** Absolute paths (`/etc/passwd`), `..` traversal, symlink-pivot escapes (`link -> /tmp/outside` followed by `link/pwned`), escaping hardlinks, setuid/setgid bits (`04755`/`02755`), zstd decompression bombs exceeding manifest caps, FIFO/socket/device entries, loose `.ssh/id_ed25519` (`0644` -> locked to `0600` in `0700` `.ssh`), >100-byte PAX paths with spaces/quotes, and truncated/trailing-garbage streams.
2. **Seven-point bit-flip matrix against `verify`:** Flip 1 bit in the encryption header, ciphertext midpoint, auth tag, inner tar header, and `manifest.txt`; delete one archived file while keeping its manifest line; inject one unlisted file into the archive. `verify` must fail with a specific error on all seven.
3. **Messy home fixture and `ENOSPC` loopback mount:** Test broken symlinks, valid relative symlinks, `0444` files, `0555` directories, a live `mkfifo` pipe, a file mutating mid-backup (TOCTOU), and a 32 MB loopback ext4 filesystem running out of space mid-write.

## Layer 3: Virtual block devices and kernel fault injection

Exercises real partitioning, filesystems, udev, and GRUB without a physical USB stick:

1. **Sparse loopback disk image (`truncate -s 8G fake-usb.img` + `losetup -P --find --show`):** Run `init --allow-loop-device-for-test`, `backup`, `add-iso`, and `verify`. Check output with `sfdisk --dump`, `fsck.vfat -n`, `e2fsck -fn`, and `grub-script-check`.
2. **Kernel SCSI emulation (`scsi_debug`):** Load `sudo modprobe scsi_debug dev_size_mb=256 sector_size=512` to test against a RAM-backed `/dev/sdX` device (`sdX1` partition naming vs `loop0p1` naming) and remove cleanly with `modprobe -r scsi_debug`.
3. **Device-mapper fault injection (`dm-flakey` and `dm-delay`):**
   - Switch a mapped test device to `error` mid-backup to simulate yanking the USB cable.
   - Inject a 1-byte read corruption (`corrupt_bio_byte`) after unmounting and remounting to prove `verify` catches NAND bit-rot.
   - Add 40-50 ms write latency (`dm-delay`) to verify GUI responsiveness, smooth progress reporting, and clean cancellation under slow USB 2.0 speeds.

## Layer 4: QEMU/KVM + OVMF UEFI end-to-end rehearsal

Uses hardware KVM acceleration (`-enable-kvm -cpu host -m 3G -smp 4`) with sparse virtual disks:

1. **True USB-bus detection test (no test bypass flags):** Attach `fake-usb.img` via `-device qemu-xhci` + `usb-storage` alongside a VirtIO internal disk (`source-os.qcow2`). Run production `sudo bloot init` inside the VM: confirm `/dev/vda` and `/dev/sda1` are refused and `/dev/sda` succeeds.
2. **10-second headless UEFI boot smoke test:** Add a small live Linux ISO (such as Alpine Standard, ~60 MB) and boot `fake-usb.img` under `OVMF_CODE_4M.fd` with `-nographic -serial stdio` to verify GRUB loopback boot automatically. Boot once under `OVMF_CODE_4M.secboot.fd` to record the exact Secure Boot block screen.
3. **Full target-OS wipe, install, and restore rehearsal:** Snapshot a source home tree (`source-truth.tsv`), run the full `bloot` prepare flow onto `fake-usb.img`, boot QEMU from the virtual USB alongside a blank sparse `target-ssd.qcow2` (`16G`), install your chosen Linux `.iso` onto `target-ssd.qcow2`, snapshot the clean fresh OS (`qemu-img snapshot -c clean-fresh-os target-ssd.qcow2`), and test both `bloot restore` and `EMERGENCY-RESTORE.sh` inside that clean OS (no Blood compiler, no `libwgpu_native.so`). Diff every restored file, SHA-256, mode, and symlink against `source-truth.tsv`, and verify fresh-OS defaults moved into `~/bloodboot-replaced/<timestamp>/`.
4. **Double-restore idempotency:** Run `bloot restore` twice in a row on the restored home directory and verify zero data loss.

## Layer 5: Physical real-USB canary (zero writes to laptop SSD)

Run only after Layers 0 through 4 are green:

1. Run `sudo f3probe --destructive --time-ops /dev/sdX` once on the blank USB stick to rule out counterfeit capacity or dead flash blocks.
2. Run `bloot init`, `backup`, and `add-iso`, unmount cleanly, physically unplug the USB for 5 seconds, plug it back in, and run `bloot verify`.
3. Copy `backup.tar.zst.age` (or `.gpg`) and `manifest.txt` to one off-USB location (phone, external drive, or encrypted cloud storage) before wiping your internal disk.
4. Boot the real USB on your laptop (Secure Boot off) into the Live OS desktop without installing, mount `BLOOT_DATA`, run `bloot verify` and `bloot restore --target /tmp/live-dry-run` in RAM, confirm hardware/Wi-Fi and opened files look right, and reboot back into your untouched current OS before deciding to wipe.
