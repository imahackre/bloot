# bloot

`bloot` is a Linux OS migration tool written in [Blood](https://github.com/anomalyco/blood) (`v0.0.28`) that puts your encrypted home backup and your next Linux `.iso` onto one USB stick, then restores your files on the fresh install.

Repository: [https://github.com/imahackre/bloot](https://github.com/imahackre/bloot)

## What bloot does

1. Formats one removable USB stick with an EFI boot partition (`BLOOT_EFI`) and a data partition (`BLOOT_DATA`), then installs GRUB for UEFI x86-64.
2. Scans chosen folders in `$HOME`, streams them into a PAX tar archive compressed with zstd, encrypts the archive (`age` or `gpg`), and writes a SHA-256 manifest plus package lists.
3. Verifies the archive by bypassing the Linux page cache, decrypting the full stream, and comparing every entry against `manifest.txt`.
4. Copies your target Linux `.iso` onto the USB, verifies its checksum, detects how to boot it (`loopback.cfg` first, then built-in distro profiles), and writes `boot/grub/grub.cfg`.
5. Previews and restores your files into `$HOME` on the new OS, moving any existing files aside into `~/bloodboot-replaced/<timestamp>/` and locking `.ssh` permissions (`0700` directory, `0600` private keys).

## USB layout

```text
USB (GPT, UEFI x86-64)
|-- Partition 1: BLOOT_EFI (FAT32, 512 MB)
|   |-- EFI/BOOT/BOOTX64.EFI    GRUB (unsigned; turn Secure Boot off)
|   `-- boot/grub/grub.cfg      Boot menu written by bloot
`-- Partition 2: BLOOT_DATA (ext4 with -O ^metadata_csum_seed,^orphan_file)
    |-- isos/<distro>.iso
    `-- bloot/
        |-- bloot               Portable CLI + TUI binary (BLOOD_CPU=generic)
        |-- EMERGENCY-RESTORE.sh Standard shell fallback (age/gpg + zstd + tar)
        |-- backup.tar.zst.age  Encrypted archive (.gpg when using gpg)
        |-- manifest.txt        Relative path, mode, size, SHA-256
        `-- packages.txt        Saved package list from the old OS
```

## Workspace layout

- `core/` (`bloot_core`): pure archive, compression, encryption, verification, USB safety gate, and GRUB menu engine.
- `cli/` (`bloot`): portable CLI and `pkg/tui` fallback binary with zero GPU or desktop library dependencies.
- `gui/` (`bloot_gui`): native Wayland/X11 desktop interface built on Blood `pkg/ui` and `pkg/ui.app` with Light/Dark semantic tokens modeled on [withden/blood-ui](https://github.com/withden/blood-ui).
- `docs/`: design notes and test specifications ([architecture.md](docs/architecture.md), [testing-plan.md](docs/testing-plan.md), [stage-0-report.md](docs/stage-0-report.md), [stage-1-report.md](docs/stage-1-report.md), [stage-2-report.md](docs/stage-2-report.md), [stage-3-report.md](docs/stage-3-report.md)).

## Current status

Stage 3 is complete on `blood 0.0.28` (`41/41` workspace tests passing, `200/200` `SimFs` crash/fault seeds passing, `0` lint findings, both `bloot.main` and `bloot_gui.main` binaries building cleanly):

- **Stage 1 (`bloot_core` backup/restore engine + CLI):** `bloot.toml` config (`pkg/toml`), path/symlink safety, deterministic `$HOME` scanning, streaming PAX tar + zstd backup with TOCTOU checks and 2-phase crash-safe commit, SHA-256 `manifest.txt`, page-cache-bypassing `verify`, conflict-preserving `restore` with dry-run preview and `.ssh` hardening, `EMERGENCY-RESTORE.sh`, and external `gpg`/`age` encryption. Verified with `MemFs`, `std.sim.sim_fs_cut_sweep`, 200-seed `SimFsFaults`, `pkg/verify` lifecycle proofs, all 10 hostile tarballs, and all 7 real-`gpg` bit-flip checks ([docs/stage-1-report.md](docs/stage-1-report.md)).
- **Stage 2 (USB safety gate, GPT/GRUB UEFI init, and ISO engine):** 11-guard `lsblk --json` + `udevadm` USB safety gate (`26`-case refusal matrix + `11`-mutant `verify.breaks` gate), standalone UEFI `BOOTX64.EFI` builder via `grub-mkimage`, distro-agnostic ISO detector (`loopback.cfg`, Ubuntu/Pop!_OS `casper`, Fedora, Arch, Alpine; explicit refusal on unsupported ISOs), atomic `add-iso` with `grub-script-check`, unprivileged `init-image` disk builder, and live Layer 3 (`sfdisk`, `fsck.vfat`, `e2fsck`, `dumpe2fs`) plus Layer 4 headless QEMU + OVMF UEFI GRUB loopback boot verification ([docs/stage-2-report.md](docs/stage-2-report.md)).
- **Stage 3 (Portable TUI + Native Desktop GUI + Layer 1 verification):** Shared `bloot_core` UI state machine (`core/ui_state.blood`) with a live `$HOME` filesystem browser, unrestricted per-file/folder include and exclude editing, and an exact scanned file preview, driving both the portable zero-GPU `pkg/tui` fallback (`bloot tui`, linked only against `libc`) and the native Wayland/X11 desktop interface (`bloot_gui` in `gui/`). Verified headlessly with `ui.lint_layout(..., strict())` and `ui.lint_contrast` (WCAG AA 4.5:1 text / 3.0:1 UI) across 132 screen/viewport/theme/200%-scale/reduced-motion combinations, synthetic click and keyboard-only Prepare/Restore/Erase-modal safety tests, `tui.lint_layout` across wide/narrow/mono terminals, and raw ANSI/OSC/CR/BiDi escape-injection sanitization checks ([docs/stage-3-report.md](docs/stage-3-report.md)).

## Host prerequisites

Development and virtual testing on Debian, Ubuntu, or Pop!_OS 24.04:

```sh
sudo apt update
sudo apt install --no-install-recommends \
  qemu-system-x86 ovmf grub-efi-amd64-bin grub-common age xorriso mtools f3
```

Pop!_OS warning: install `grub-efi-amd64-bin` and `grub-common` only. Do not install the `grub-efi-amd64` metapackage on a `systemd-boot` host, because its package scripts can alter your laptop's own EFI boot setup.

## Commands

| Command | Purpose |
| --- | --- |
| `bloot tui [--restore]` | Launch interactive terminal UI (zero GPU or desktop library dependencies) |
| `bloot devices` | List block devices and USB safety eligibility (`ELIGIBLE` vs `LOCKED`) |
| `sudo bloot init <device> --confirm <name>` | Partition a verified removable USB drive and install UEFI GRUB |
| `bloot init-image <file.img>` | Build an unprivileged bootable GPT UEFI USB disk image for virtual testing |
| `bloot add-iso <file> --efi DIR --data DIR` | Inspect `.iso`, verify SHA-256, copy atomically, and regenerate `grub.cfg` |
| `bloot config init [FILE]` | Write a starter `bloot.toml` configuration |
| `bloot scan` | Preview selected home directories, file counts, and total size |
| `bloot backup <usb>` | Stream, compress, encrypt, and write manifest atomically |
| `bloot verify <usb>` | Drop page cache, decrypt, and check every file against `manifest.txt` |
| `bloot restore <usb>` | Run dry-run conflict preview (default) or `--apply` safe restore into `$HOME` |

## Development checks

```sh
blood check
blood test --show-output
blood lint
blood build
blood run
```

## License

MIT. See [LICENSE](LICENSE).
