# Stage 2 report

Date: 2026-12-31
Host: Pop!_OS 24.04 LTS (`x86_64`, Linux `7.2.15-76070215-generic`, Intel Core i5-1135G7 with `/dev/kvm`, 7.5 GiB RAM)
Toolchain: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`

## Core engine and CLI built

Stage 2 added the USB safety gate, GPT partitioning, standalone UEFI GRUB generation, distro-agnostic ISO inspection, and `grub.cfg` rendering to `core/` (`bloot_core`) and exposed the new commands in `cli/` (`bloot`):

- `core/usb_gate.blood`: `std.json.Cursor` parser for `lsblk --json -b` (handling both native JSON booleans/integers and legacy stringified fields, plus both `mountpoints` arrays and single `mountpoint` values with recursive `children`), `udevadm` property parser, partition path helper (`partition_path_for`, mapping `/dev/sdb` to `/dev/sdb1` and `/dev/loop0` to `/dev/loop0p1`), candidate classifier (`classify_usb_candidates`), and the 11-guard `validate_usb_target` gate. Every production call runs with all 11 guards locked on (`InvalidDevicePath`, `DeviceNotFound`, `NotWholeDisk`, `ReadOnlyMedia`, `NotUsbBus`, udev `ID_BUS`, `NotRemovable`, `BacksSystemMount`, `BacksSwap`, `BacksEncryptedOrLvm`, `UndersizedDevice`, and exact basename `ConfirmationMismatch`).
- `core/iso.blood`: filename sanitizer (`sanitize_iso_filename`), `xorriso -find` and `-pvd_info` parsers, SHA-256 verification before copying, and `detect_iso_profile`. Detection checks `/boot/grub/loopback.cfg` and `/boot/grub2/loopback.cfg` first, then falls back to verified distro layouts: Ubuntu and Pop!_OS `casper` (including versioned `/casper_pop-os_.../` directories), Fedora Live (`images/pxeboot` or `LiveOS/squashfs.img` + `isolinux`), Arch Linux `archiso`, and Alpine Linux live ISOs. Unrecognized images fail with `UnsupportedIso` before any bytes are written.
- `core/grub.blood`: standalone `x86_64-efi` image builder (`build_grub_efi_image`) using `grub-mkimage` with an embedded early config that locates `BLOOT_EFI` by label and loads `($root)/boot/grub/grub.cfg`, `grub.cfg` rendering for every boot profile (with optional serial console directives), `render_ovmf_selftest_grub_cfg` for headless UEFI boot tests, and `grub-script-check` syntax validation.
- `core/usb_init.blood`: `run_usb_init` (for real removable USB sticks or explicit `--allow-loop-device-for-test` loopback devices), unprivileged `init_usb_image` (building complete GPT + FAT32 `BLOOT_EFI` + ext4 `BLOOT_DATA` images with `sfdisk`, `mkfs.vfat`, `mtools`, and `mkfs.ext4 -O ^metadata_csum_seed,^orphan_file -d` without `sudo`), and atomic `run_add_iso` (verify SHA-256 -> stream copy `.tmp` -> re-verify SHA-256 -> rename -> regenerate and `grub-script-check` `grub.cfg`).
- `cli/main.blood`: added `bloot devices`, `bloot init <device> --confirm <basename>`, `bloot init-image <file.img>`, and `bloot add-iso <iso> --efi DIR --data DIR`.
- `scripts/layer3_sudo_loopback.sh`: optional root helper script for testing `sudo bloot init --allow-loop-device-for-test` on a sparse `losetup -P` loopback device.

## Host findings from live probing

1. **GRUB 2.12 uses unified `linux` on `x86_64-efi`:** `/usr/lib/grub/x86_64-efi/` on Pop!_OS 24.04 does not ship a separate `linuxefi.mod`; the `linux` module handles UEFI Linux booting. Using `grub-mkimage` instead of `grub-install` builds `EFI/BOOT/BOOTX64.EFI` without root privileges and never touches host EFI NVRAM or `/boot/efi`.
2. **`mke2fs 1.47.0` ext4 defaults:** Passing `-O ^metadata_csum_seed,^orphan_file` to `mkfs.ext4` strips both features, confirmed by `dumpe2fs -h` and verified by GRUB mounting `BLOOT_DATA` directly inside OVMF UEFI.
3. **`xorriso -pvd_info` casing:** `xorriso 1.5.6` prints `Volume Id    : ...` on stdout and `Volume id    : '...'` on stderr. `parse_xorriso_pvd_volume_id` matches case-insensitively and strips optional single quotes.

## Verification results

All Stage 0, Stage 1, and Stage 2 checks passed:

- `blood check --all-errors`: `ok: check`
- `blood lint`: `ok: 0 lint findings`
- `blood test --show-output`: `30/30` workspace tests passed (`0` failed, `0` skipped, `0` refused)
- `blood test --engine vm`: Stage 2 pure suites (`usb_gate` `2/2`, `iso_profile` `1/1`) passed in the Blood VM
- **Layer 0 USB safety gate (`core/usb_gate_tests.blood`):** Verified real Pop!_OS `lsblk 2.39.3` JSON parsing, legacy stringified `lsblk` fields, `udevadm` parsing, partition naming (`sdb1` vs `loop0p1` vs `nvme0n1p1`), a 26-case refusal and acceptance matrix with `verify.ReachTracker` non-vacuity checks, and an 11-mutant `verify.breaks` gate proving that disabling any individual safety guard breaks the suite.
- **Layer 0 and host ISO/GRUB suite (`core/iso_grub_tests.blood`):** Verified all 5 boot profiles (`loopback.cfg`, Ubuntu/Pop!_OS `casper`, Fedora, Arch, Alpine), filename sanitization, SHA-256 mismatch rejection, unsupported ISO refusal without copying, multi-ISO `run_add_iso`, and `grub-script-check` on every generated `grub.cfg`.
- **Layer 3 disk-image verification (`core/layer3_layer4_tests.blood`):** Built a 96 MiB GPT disk image via `init_usb_image` and confirmed `sfdisk --dump` GPT layout (`BLOOT_EFI` + `BLOOT_DATA`), `fsck.vfat -n` (0 errors), `e2fsck -fn` (0 errors), and `dumpe2fs -h` (volume name `BLOOT_DATA` with neither `metadata_csum_seed` nor `orphan_file`).
- **Layer 4 live headless QEMU + OVMF UEFI boot (`core/layer3_layer4_tests.blood`):** Booted the generated `fake-usb.img` under `qemu-system-x86_64 -machine q35 -nographic -serial stdio` with `/usr/share/OVMF/OVMF_CODE_4M.fd` over emulated USB (`-device qemu-xhci -device usb-storage`). OVMF launched `BOOTX64.EFI`, loaded `BLOOT_EFI/boot/grub/grub.cfg`, mounted ext4 `BLOOT_DATA`, mounted `/isos/alpine-sim.iso` via GRUB `loopback`, confirmed `(loop)/boot/grub/loopback.cfg`, printed `BLOOT_OVMF_LOOPBACK_OK` over serial stdio, and halted cleanly.
- **CLI build and smoke test (`blood build bloot.main`):** Linked cleanly. Running `bloot devices` marked `/dev/sda` (`bus=sata`) and `/dev/zram0` as `[LOCKED]`, `bloot init /dev/sda --confirm sda` exited non-zero without touching the disk, and `bloot init-image` produced a valid GPT image confirmed by `sfdisk --dump`.

## Next stage

Stage 3 will add the `pkg/tui` fallback in `cli/` (with Layer 1 `terminal.sanitize` escape-injection tests) and the native `gui/` (`bloot_gui`) desktop interface built on Blood `pkg/ui` and selected components adapted from `withden/blood-ui` (`0.0.28`), verified with headless `ui.lint_layout` and keyboard-only safety-lock tests.
