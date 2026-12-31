# Stage 3 report

Date: 2026-12-31
Host: Pop!_OS 24.04 LTS (`x86_64`, Linux `7.2.15-76070215-generic`)
Toolchain: `blood 0.0.28 (#de7e0ab5, store vintage #b6a0044a)`

## Summary

Stage 3 adds two user interfaces over the same `bloot_core` state machine: a portable `pkg/tui` terminal interface inside `cli/` (`bloot tui`) and a native Wayland/X11 desktop interface in a new workspace member `gui/` (`bloot_gui`). Both interfaces cover the 4-step Prepare USB flow (Drive, Backup, Add ISO, Verify) and the single-screen Restore flow with mandatory Dry-Run Preview.

Every workspace check passed with zero warnings:

- `blood check --all-errors`: `ok: check`
- `blood lint`: `ok: 0 lint findings` across `core`, `cli`, and `gui`
- `blood test --show-output`: `41/41` tests passing (`30` from Stages 0-2, `4` shared UI state and browser tests in `core`, `4` Layer 1 TUI tests in `cli`, and `3` Layer 1 GUI tests in `gui`)
- `blood build bloot.main`: linked cleanly with `ldd` showing only `libc.so.6`, `linux-vdso.so.1`, and `ld-linux-x86-64.so.2` (zero GPU, Wayland, or X11 libraries)
- `blood build bloot_gui.main`: linked cleanly against `libwayland-client.so.0`, `libxcb.so.1`, `libxkbcommon.so.0`, `libwgpu_native.so`, `libharfbuzz.so.0`, `libfontconfig.so.1`, and `libfreetype.so.6`

## Shared state machine (`core/ui_state.blood`)

Both frontends dispatch `bloot_core.AppMsg` into `bloot_core.reduce_app_msg` and mutate a single `bloot_core.AppState` struct. Safety locks live inside `bloot_core` instead of being duplicated per frontend:

1. Selecting an ineligible block device (internal NVMe/SATA disk, root/swap parent, partition, read-only, or undersized media) is refused in state before any modal can open.
2. `can_confirm_erase` returns `true` only when the erase modal is open, the selected device is eligible, and `erase_confirm_input` equals the exact device basename (such as `sdb`).
3. Step 2 uses a live `$HOME` filesystem browser instead of fixed preset folders. Users start with an empty selection, drill into any directory depth, toggle hidden dotfiles, pick individual files or folders, uncheck specific child files inside an included folder (creating root-anchored `./path` or relative exclusions in `core/config.blood`), add or remove any exclusion rule, edit the source root and backup output path, and inspect the exact paginated list of included and skipped files produced by `bloot_core.scan_home`.
4. `can_start_backup` requires at least one selected path, scanned total bytes within `usb_free_bytes`, and matching passphrases of at least 8 characters.
5. `can_add_iso` requires a verified supported boot profile that fits in remaining USB space.
6. `can_apply_restore` requires `restore_preview_done == true`, and editing the backup directory, target home path, or passphrase resets `restore_preview_done` back to `false`.
7. Completing a backup or adding an ISO resets all Step 4 verification flags back to `Pending`.

Live user actions run through `bloot_core.execute_live_effect`, which invokes the Stage 1 and Stage 2 operations (`list_host_block_devices`, `load_browser_entries_fs`, `scan_home`, `run_usb_init`, `run_backup`, `recover_backup_dir`, `inspect_iso_file`, `run_add_iso`, `run_verify`, `preview_restore`, `run_restore`). Four unit tests in `core/ui_state_tests.blood` verify these transitions, real `MemFs` directory browsing and child cherry-pick exclusions, `format_bytes`, and UTF-8 safe `truncate_middle`.

## Portable terminal interface (`cli/tui_app.blood`, `cli/tui_tests.blood`)

`cli/package.blood` adds `tui`, `terminal`, and `ui.tokens` (all zero-C Blood packages) and wires `bloot tui [--home DIR] [--backup-dir DIR] [--restore]` into `cli/main.blood`.

- Layout adapts between a 22-cell left step rail (`>= 84` columns) and a stacked top mode/step bar (`< 84` columns) with a scrollable main pane.
- The erase modal renders inside a focus-trapping `v.overlay` where `Confirm Erase` stays disabled until the exact basename is typed, bare `Enter` never confirms erase, and `Esc` closes the modal and clears the typed name.
- All untrusted external text (device paths, models, serials, scan preview paths, backup progress paths, ISO names, restore preview paths, and error text) passes through `v.text_untrusted` or `terminal.sanitize`.

Four Layer 1 TUI tests in `cli/tui_tests.blood` drive `tui.TestApp` headlessly:

1. `tui.lint_layout` reports 0 layout issues on every Prepare step, empty drive state, locked/unlocked erase modal, backup progress + error banner, supported/unsupported ISO state, Verify screen, and Restore pre/post preview across `100x32`, `72x24`, and monochrome `80x24` terminals.
2. Synthetic clicks and key presses verify that internal `/dev/nvme0n1` cannot be selected, disabled `Confirm Erase` ignores clicks, wrong input (`sda`) keeps the button locked, `Esc` cancels and clears input, bare `Enter` with `sdb` does not erase, and explicit confirmation advances to Step 2.
3. Synthetic Prepare and Restore runs verify that `Restore Files to Home` ignores activation until `Dry-Run Preview` finishes.
4. Hostile filenames containing raw CSI color codes (`\x1b[31m`), an OSC window-title sequence (`\x1b]0;PWNED_TITLE\x07`), carriage-return overwrite (`\r`), and a BiDi override (`U+202E`) are fed into both scan and restore previews; every rendered grid row passes `!terminal.has_term_hazard(row)` and contains no leaked OSC title payload.

## Native desktop interface (`gui/`)

`workspace.blood` adds `"gui"` as the third workspace member (`bloot_gui`), built on `pkg/ui` and `pkg/ui.app`.

- `gui/theme.blood` defines Light and Dark `BlootPalette` token sets modeled on `withden/blood-ui` semantic roles (`bg`, `rail_bg`, `surface`, `surface_alt`, `text`, `text_muted`, `border`, `accent`, `danger`, and opaque status soft surfaces) calibrated above 6.0:1 contrast in both modes.
- `gui/components.blood` implements `bloot_button`, `bloot_badge`, `bloot_alert`, `bloot_card`, `bloot_checkbox_row`, `bloot_progress`, and `bloot_text_field` with explicit sRGB hover/pressed shifts, non-color text status prefixes (`[OK]`, `[LOCKED]`, `[WARN]`, `[PASS]`, `[PENDING]`), `ui.DISABLED` / `ui.describe_switch` semantics, and scalable font and padding metrics from `100%` to `200%`.
- `gui/app.blood` uses `v.vp()` (never `v.width()` or `v.height()`) and a single root background fill. Wide viewports render a 220 pt left step rail beside a scrollable main pane capped at `680 pt`; viewports below `800 pt` or at `>= 150%` text scale collapse the rail into a top bar and stack action buttons vertically so `640x480` at `200%` text scale stays free of clipping and overlap.
- `gui/main.blood` launches the live desktop window through `ui.app.run` with `provide { std.sys.Host, std.os.Libc, ui.WindowHost, bloot_core.PosixModes, bloot_core.GpgCrypto }`.

Three Layer 1 headless GUI tests in `gui/gui_tests.blood` run without a display server using `ui.Scene.open`, `ui.FakeShell`, and `ui.OutlineText`:

1. A full matrix renders 11 screen states (Drive populated, Drive empty, Erase Modal locked, Erase Modal unlocked, Backup with error banner and progress, ISO supported, ISO unsupported, Verify pending, Verify passed, Restore pre-preview, Restore post-preview) across 3 viewports (`640x480`, `1024x700`, `1440x900`), 2 themes (`Dark`, `Light`), 2 text scales (`100%`, `200%`), and reduced motion (`w.prefer(.Reduced)`). All 132 frames pass `ui.lint_layout(..., ui.LayoutLintConfig.strict())` with 0 findings and `ui.lint_contrast(..., ui.ContrastConfig { min_text: 4.5, min_ui: 3.0 })` with 0 findings.
2. Synthetic pointer `Down`/`Up`, `Focus`, `Commit`, and `Key` events via `w.input_with` verify that `/dev/nvme0n1` ignores clicks, disabled `Confirm Erase` ignores clicks, wrong input (`sda`) keeps the button disabled, `Esc` closes the modal and clears input, bare `Enter` with `sdb` still refuses to erase, and clicking the unlocked `Confirm Erase` button completes preparation.
3. Synthetic `Input.Activate`, `Input.Focus`, and `Input.Commit` events complete Backup, Add ISO, Verify, and Restore (including the Dry-Run Preview lock) with keyboard navigation alone.
