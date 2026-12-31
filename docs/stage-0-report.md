# Stage 0 report

Date: 2026-12-31
Host: Pop!_OS 24.04 LTS (`x86_64`, Linux `7.2.15-76070215-generic`, Intel Core i5-1135G7 with `/dev/kvm`, 7.5 GiB RAM)
Toolchain: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`

## Core primitive probes

All four Stage 0 probes are implemented in `core/stage0.blood` and verified in `core/stage0_tests.blood` (`blood test` passes 6/6 workspace tests, `blood check` passes, `blood lint` reports `0 lint findings`, and `blood build bloot.main` links and runs cleanly):

1. **`pkg/tar` PAX round-trip and escape rejection:** Verified streaming `tar.Writer` (`tar.Format.Pax`) and `tar.Reader` (`tar.Options.extract()`) across paths longer than 100 bytes (`>110` bytes), preserving modes and data, and rejecting a crafted `../escape.txt` entry with `tar.Error.PathRejected`.
2. **Streaming `std.compress.zstd` and system `tar` interop:** Verified 64 KiB chunked streaming through `std.compress.zstd.Encoder` (`checksum: true`) and `Decoder`. Also ran system `zstd -d` and GNU `tar -tf` against the Blood-produced archive, confirming standard Linux tools unpack `bloot` archives without custom tooling.
3. **POSIX permissions and symlinks (valid and broken):** Verified `std.sys.Fs.lstat` and `std.sys.Fs.read_link` during packing and `std.os.fchmod` (via `fd.borrow().raw_fd()`, bypassing `umask`) plus `std.sys.Fs.symlink` during unpacking. Confirmed exact mode restoration for `.ssh/` (`0700`), `.ssh/id_ed25519` (`0600`), and `bin/run.sh` (`0755`), and confirmed both a valid relative symlink (`../doc.txt`) and a broken symlink (`missing_target.txt`) survive intact. Directory modes apply deepest-first so read-only parent directories do not block child extraction.
4. **External encryption over stdin pipe (`std.sys.spawn_io`):** Verified `gpg` (`--batch --yes --pinentry-mode loopback --passphrase-fd 0 --symmetric --cipher-algo AES256`) inside an isolated `0700` temp `--homedir`, piping the passphrase via stdin (never CLI `argv`). Confirmed byte-identical decryption with the right passphrase, failure on a wrong passphrase, and failure after flipping 1 bit in the ciphertext. (`age` is not yet installed via `apt`; `has_tool` is in place and `age` support will activate alongside `gpg` in Stage 1.)

## Audit of `withden/blood-ui`

Inspected `https://github.com/withden/blood-ui.git` at commit `8e6415f` (MIT license):

- **Structure:** Copy-in component registry (`public/r/*.json`, `src/styles/`, `src/primitives/`, `src/components/`) containing 44 UI components built on Blood `pkg/ui`, including every building block `bloot_gui` needs (`button`, `card`, `badge`, `checkbox`, `input`, `label`, `progress`, `alert`, `alert_dialog`, `dialog`, `divider`, `tabs`, `table`, `empty`, `spinner`, `toast`, `icon`).
- **Design tokens:** `src/styles/theme.blood` defines clean Light/Dark semantic tokens (`Theme` struct with `background`, `foreground`, `card`, `primary`, `secondary`, `muted`, `destructive`, `border`, `ring`) as plain values with zero global state.
- **Blood `0.0.28` compatibility finding:** `package.blood` pins `toolchain: "0.0.23"` and uses `0.0.23` closure syntax (`|mut v| { ... }` and `|mut ui.View<Msg>| -> ()`) plus older `ui` calls (`v.button_box`, `v.text_box`). Blood `0.0.28` rejects the old `0.0.23` lock pin directly, so `withden/blood-ui` should not be added as an unpatched Git dependency.
- **Stage 3 integration plan:** Follow BloodUI's own copy-in workflow (`AGENT_GUIDE.md`): copy only the needed components and `styles/` into `gui/`, run `blood rewrite --to 0.0.28 --from 0.0.23 --apply` on those copied modules, reconcile any remaining `pkg/ui` signature diffs against `blood 0.0.28`, and verify every screen with headless `ui.lint_layout`.

## Decisions and notes for Stage 1

- `pkg/tar` (`v0.0.28`) passed all streaming, PAX, permission, symlink, and security checks, so `bloot_core` stays on pure Blood `pkg/tar` + `std.compress.zstd` instead of shelling out to system `tar`.
- `core/package.blood` declares `ffi: Ffi {}` (with `allow_ffi: true` in `cli/package.blood`) solely for `std.os.Libc` (`std.os.fchmod`); no custom C code or symbols are needed in `core` or `cli`.
- Install `age` and QEMU/GRUB test packages (`qemu-system-x86`, `ovmf`, `grub-efi-amd64-bin`, `grub-common`, `xorriso`, `mtools`, `f3`) before Stage 2 and Stage 4.
