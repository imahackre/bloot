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
- `docs/`: design notes and test specifications ([architecture.md](docs/architecture.md), [testing-plan.md](docs/testing-plan.md), [stage-0-report.md](docs/stage-0-report.md)).

## Current status

Stage 0 is complete on `blood 0.0.28`:

- Workspace scaffolded at `core/` and `cli/` with `tar` and `verify` locked.
- Verified `pkg/tar` PAX round-trips and parent-escape rejection (`PathRejected`).
- Verified streaming `std.compress.zstd` compression and decompression plus interoperability with system `zstd` and GNU `tar`.
- Verified POSIX permission restoration (`0700`, `0600`, `0755`) across `umask` via `std.os.fchmod`, plus valid and broken symlink preservation via `std.sys.Fs.lstat` and `read_link`.
- Verified external encryption round-trip, wrong-passphrase rejection, and single-bit ciphertext tamper rejection over `std.sys.spawn_io` stdin piping.
- Audited `withden/blood-ui` (`8e6415f`) for Stage 3 integration (see [docs/stage-0-report.md](docs/stage-0-report.md)).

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
