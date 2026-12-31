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
- `gui/` (`bloot_gui`, Stage 3): native desktop interface built on Blood `pkg/ui` and selected components adapted from [withden/blood-ui](https://github.com/withden/blood-ui).
- `docs/`: design notes and test specifications ([architecture.md](docs/architecture.md), [testing-plan.md](docs/testing-plan.md), [stage-0-report.md](docs/stage-0-report.md), [stage-1-report.md](docs/stage-1-report.md)).

## Current status

Stage 1 is complete on `blood 0.0.28` (`25/25` workspace tests passing, `200/200` `SimFs` crash/fault seeds passing, `0` lint findings, `blood build bloot.main` clean):

- Implemented `bloot_core` modules for `bloot.toml` config (`pkg/toml`), path and symlink safety, deterministic `$HOME` scanning, streaming PAX tar + zstd backup with TOCTOU checks and 2-phase crash-safe commit, SHA-256 `manifest.txt`, page-cache-bypassing `verify`, conflict-preserving `restore` with dry-run preview and `.ssh` hardening, `EMERGENCY-RESTORE.sh` generation, and external `gpg` (passphrase stdin) plus `age` (identity stdin) encryption.
- Wired working Stage 1 CLI commands in `cli/` (`config init`, `scan`, `backup`, `verify`, `restore --dry-run/--apply`) and verified them with a live `/tmp` CLI smoke test.
- Verified Layer 0 (`MemFs`, `std.sim.sim_fs_cut_sweep` on backup overwrite and restore conflict, 200-seed `SimFsFaults` fuzzing, `pkg/verify` lifecycle `Spec.explore` + `ReachTracker` + 6-mutant `verify.breaks` gate, randomized tree `verify.property`) and Layer 2 (all 10 hostile tarballs, all 7 real-`gpg` bit-flip checks, real `age-keygen` round-trip, messy home with `mkfifo`/`0444`/`0555`, and deterministic TOCTOU mutation). See [docs/stage-1-report.md](docs/stage-1-report.md).

## Host prerequisites

Development and virtual testing on Debian, Ubuntu, or Pop!_OS 24.04:

```sh
sudo apt update
sudo apt install --no-install-recommends \
  qemu-system-x86 ovmf grub-efi-amd64-bin grub-common age xorriso mtools f3
```

Pop!_OS warning: install `grub-efi-amd64-bin` and `grub-common` only. Do not install the `grub-efi-amd64` metapackage on a `systemd-boot` host, because its package scripts can alter your laptop's own EFI boot setup.

## Commands (target v1 interface)

| Command | Purpose |
| --- | --- |
| `sudo bloot init <device>` | Partition a verified removable USB drive and install GRUB |
| `bloot scan` | Preview selected home directories, file counts, and total size |
| `bloot backup <usb>` | Stream, compress, encrypt, and write manifest atomically |
| `bloot verify <usb>` | Drop page cache, decrypt, and check every file against `manifest.txt` |
| `bloot add-iso <file> <usb>` | Copy an `.iso`, check SHA-256, and regenerate `grub.cfg` |
| `bloot restore <usb>` | Run dry-run conflict preview, then restore safely into `$HOME` |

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
