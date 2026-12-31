# Stage 1 report

Date: 2026-12-31
Host: Pop!_OS 24.04 LTS (`x86_64`, Linux `7.2.15-76070215-generic`, Intel Core i5-1135G7 with `/dev/kvm`, 7.5 GiB RAM)
Toolchain: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`

## Core engine and CLI built

Stage 1 implemented the archive, verification, restore, and configuration engine in `core/` (`bloot_core`) and wired the Stage 1 commands in `cli/` (`bloot`). `core/package.blood` added pure `toml 0.1.0` alongside `tar` and test-only `verify`.

The core library is organized into ten modules:

- `core/error.blood`: unified `BlootError` enum, linear descriptor close helpers, and the `FileModes` service. `PosixModes` checks `std.sys.Fs.native_fd(fd)` before calling `std.os.fchmod`, so host runs enforce exact permissions while `MemFs` and `SimFs` tests run with `NoopModes` and never touch kernel descriptors.
- `core/path_safety.blood`: relative path checks (rejecting empty paths, leading or trailing slashes, backslashes, NUL bytes, `.` and `..` segments, and paths over 4096 bytes), symlink containment checks, setuid/setgid stripping (`mode & 0o777`), `.ssh` hardening (`0700` on `.ssh`, `0600` on private keys and `config`), and component-by-component ancestor checks (`assert_no_symlink_ancestors` and `ensure_safe_parent_dirs`).
- `core/config.blood`: `bloot.toml` parsing, validation, and canonical formatting via `pkg/toml`. Unknown top-level or `[backup]` keys fail immediately so typos such as `exlcude` cannot silently drop an exclusion. Default exclusions prune `.cache`, `node_modules`, `.local/share/Trash`, `bloodboot-replaced`, `*.img`, `*.qcow2`, `*.iso`, `*.vdi`, and `*.vmdk`.
- `core/manifest.blood`: streaming SHA-256 (`std.crypto.Sha256` + `std.enc.hex_32`) and versioned `manifest.txt` (`# bloot-manifest v1`) codec binding cipher, archive name, archive byte size, archive SHA-256, entry count, total payload bytes, and per-entry type, octal mode, size, hash or symlink target, and escaped relative path.
- `core/crypto.blood`: `CryptoCodec` service with `GpgCrypto`, `AgeIdentityCrypto`, test-only `SimCrypto`, and `EMERGENCY-RESTORE.sh` generation.
- `core/scan.blood`: deterministic `scan_home` walker using `lstat`, pruning excluded subtrees before descending, skipping special files (`FileKind.Other`) and external symlinks with explicit skip reasons, and substituting canonical modes (`0755`/`0644`/`0777`) when virtual test layers report `st.mode == 0`.
- `core/backup.blood`: streaming PAX tar + zstd (`checksum: true`) packing with TOCTOU length checks (`stat_fd` before and after reading plus exact byte counting), external encryption, and a crash-safe 2-phase commit with `.prev/` snapshot and `recover_backup_dir`.
- `core/verify.blood`: `POSIX_FADV_DONTNEED` cache bypass (`std.sys.advise_file`), archive size and SHA-256 verification, full decryption to an isolated temp file, bounded zstd decoding (`DecodeOptions.max_out` derived from the manifest), tar extraction-mode verification, trailing-data refusal (`reader.expect_end()`), and 100% manifest cross-checking.
- `core/restore.blood`: read-only `preview_restore` dry run and hardened `run_restore` / `extract_tar_zst_safe` that verify before touching `$HOME`, move conflicting files into `~/bloodboot-replaced/<timestamp>/` (appending `.1`, `.2` on repeated runs so prior replaced copies stay intact), stream regular files to exclusive `O_NOFOLLOW` temp files before atomic rename, and apply directory modes deepest-first.
- `core/lifecycle.blood`: pure USB lifecycle state machine tracking `phase`, `backup_gen`, `verified_backup_gen`, dirty flags, and temp-file cleanup for exhaustive `pkg/verify` model checking.

The CLI (`cli/main.blood`) exposes `bloot config init`, `bloot scan`, `bloot backup`, `bloot verify`, and `bloot restore` (defaulting to dry-run preview unless `--apply` is passed). Secrets are read only from environment variables (`BLOOT_PASSPHRASE`, `--passphrase-env`, or `BLOOT_AGE_IDENTITY_FILE`) or stdin, never from CLI flags.

## Empirical finding on `age 1.1.1` and `gpg`

Testing `/usr/bin/age` (`1.1.1`) showed that `age --passphrase` (`-p`) opens `/dev/tty` directly and blocks when given a passphrase on stdin without a PTY. By contrast, `age --encrypt -i -` and `age --decrypt -i -` accept an `age-keygen` or SSH private key cleanly over stdin via `std.sys.spawn_io`, and `gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 --symmetric --cipher-algo AES256` with an isolated `0700` temp `--homedir` accepts user passphrases over stdin with no TTY requirement. `bloot` therefore defaults to `gpg` for passphrase backups and supports `age` via identity-key stdin piping.

## Verification results

All Stage 0 and Stage 1 checks passed:

- `blood check --all-errors`: `ok: check`
- `blood lint`: `ok: 0 lint findings`
- `blood test --show-output`: `25/25` passed (`0` failed, `0` skipped, `0` refused)
- `blood test --seeds 0:200 -k "sim fs fault"`: `200/200` fault and power-loss seeds passed under `SimFsFaults` (`eio_at`, `space` for `ENOSPC`, `read_eio_at`, `meta_eio_at`, `short_write_at`, `ordered_volatile: true`, `subsector_tear: true`)
- `blood test --engine vm`: `7/7` pure tests (`config`, `manifest`, `lifecycle`, `stage0 tar`) passed in the Blood VM. Tests using `std.sys.MemFs` and `std.sim.SimDisk` execute natively because both layers hold `Shared<Mutex<...>>`.
- `std.sim.sim_fs_cut_sweep`: passed on both `backup` overwrite (every mutating edge and crash seed recovers a complete verifiable v1 or v2 backup via `recover_backup_dir`) and `restore` conflict handling (every mutating edge and crash seed preserves pre-existing `$HOME` files intact at the target or under `bloodboot-replaced/<timestamp>/`).
- `pkg/verify` model checking, reachability, and mutation gate: `Spec.explore` proved all reachable lifecycle states, `ReachTracker` verified non-vacuous coverage of `Verified`, `ReadyToWipe`, and `Restored`, and `verify.assert_all_break` caught all 6 mutants (`skip_dirty_on_backup`, `skip_verify_gate_on_wipe`, `leak_temp_on_cancel`, `allow_abs_path`, `keep_setuid_bit`, `skip_ssh_lock`). Running `verify.breaks` originally caught that `skip_dirty_on_backup` survived until `backup_gen` and `verified_backup_gen` were added to `UsbState`.
- Layer 2 hostile tarball suite: all 10 hostile archives passed (absolute path, `..` traversal, in-archive and pre-existing symlink pivots, hardlinks, `04755`/`02755` setuid/setgid stripping, zstd decompression bomb cap, crafted USTAR FIFO `'6'` and char-device `'3'` blocks, loose `.ssh`/`id_ed25519` locking to `0700`/`0600`, >100-byte PAX path with spaces/quotes/UTF-8, and truncated plus trailing-garbage streams).
- Layer 2 bit-flip and host tests: all 7 bit-flip and archive tamper cases passed against `verify` with real `gpg`, real `age-keygen` round-trip and wrong-key rejection passed, SHA-256 matched NIST FIPS 180-4 vectors and system `sha256sum`, the messy home fixture (`mkfifo`, `0444` file, `0555` dir, valid/broken/external symlinks, exclusions, `EMERGENCY-RESTORE.sh` shell pipeline) passed, and the deterministic `ToctouShrinkFs` test triggered `FileChangedDuringBackup` while leaving the prior backup intact.
- `blood build bloot.main`: linked cleanly and passed a live `/tmp` CLI smoke test covering `config init`, `scan`, `backup`, `verify`, default dry-run `restore`, and `restore --apply` (confirming `700` on `.ssh`, `600` on `.ssh/id_ed25519`, and conflict preservation).

## Next stage

Stage 2 will add the USB safety gate (`lsblk --json` and `udevadm` validation with `std.sys.Process.Test` and `verify.breaks` mutation checks), GPT partitioning and GRUB UEFI setup (`init`), and distro-agnostic `.iso` inspection and `grub.cfg` generation (`add-iso`), verified under Layer 3 loopback/`scsi_debug` and Layer 4 QEMU/KVM + OVMF tests.
