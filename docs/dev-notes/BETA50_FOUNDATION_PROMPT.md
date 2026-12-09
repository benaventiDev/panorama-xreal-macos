# Beta 5.0 — Foundation: ledger + merge, renames, logging, PID auto-detect, docs
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — housekeeping + build engineering; all decisions made.
# NOTE: "POC" numbering is retired — this project is a beta product named
# Panorama. Notes file for this session: BETA50_NOTES.md.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project root: `<repo-root>/`.
Swift app: `poc-swift-display/XrealPOC2/` (branch `poc-4j4-packaging`,
UNCOMMITTED working tree — see gate 0). Rust: `poc-rust-drivers/`.

READ FIRST:
1. `poc-swift-display/XrealPOC2/XrealPOC2/4J4_NOTES.md` — Part A ledger
   (gate 0) and the Air feedback items this milestone starts addressing
   (#10 logging, #3 build split, #1 uninstall).
2. `planning/xreal-mac-app-pocs.md` §BETA 5 — scope and what is NOT here
   (first-run repair, pitch bug, features → 5.1/5.2).
3. `poc-rust-drivers/POC1_NOTES.md` §Attempt 1 — the PID story for Task D/E.

## Gate 0 — Settle 4J-4 (nothing proceeds until this is done)

1. Walk the user through the Part A ledger (11 rows, wear-test). Record
   pass/fail per row in 4J4_NOTES. Trivial fixes allowed; anything bigger
   is recorded + user decides if it blocks.
2. With user approval: commit the 4J-4 working tree on its branch, merge to
   main. Only then branch `beta-5.0-foundation`.

## Task A — Renames

Swift side (full rename): Xcode project/target/scheme/folder XrealPOC2 →
**Panorama**; log file `/tmp/XrealPOC2.log` → `/tmp/Panorama.log`; log tags
`POC4J`/`POC4I`/`FIX1`/`AV6` → unified under the new logger (Task B) with
subsystem categories (keep grep-ability: topology/mirror/capture/attach/
tracking/config). Update bridging-header and Run Script paths. The notes
files keep their historical names — do NOT rename history.
Rust side (conservative rename): folder `poc-rust-drivers` →
`panorama-drivers`, crate display name updated — but KEEP the dylib
filename `libxreal_imu.dylib` and the `xreal_*` C API prefix (they describe
the hardware, not the product; renaming them is FFI churn for zero gain).
Update every pbxproj/script path that references the old folder name.
Renaming the folders moves both git repos' directories — verify both repos
healthy after (`git status`, `git log`) and the app builds + runs from the
renamed tree. Top-level folder `poc-swift-display` → `panorama-app`
(same care).

## Task B — Logging overhaul (Air feedback #10, user's "Spring Boot" ask)

Replace `poc4jLog`/`poc4iLog`/`pocEmit` family with one wrapper (swift-log
or os.Logger + custom file sink — session's choice, justify briefly):
- Levels debug/info/warn/error; category per subsystem.
- EVERY line: wall-clock timestamp `HH:MM:SS.mmm` (+ date in file header).
- Sinks: file (`/tmp/Panorama.log`, keep the async-queue lesson from FIX-1's
  stdout-hang postmortem — never block a thread on logging) + unified
  logging so Console.app works.
- Runtime verbosity toggle: menu-bar and Settings (About tab), persisted.
- NO log call is deleted in this migration — every existing line maps to a
  level (chatty per-frame stuff → debug).

## Task C — Dev/prod defaults (Air feedback #3, build-split half only)

Debug builds: default log level debug ("the more logs the better").
Release builds: default info. Nothing else from #3 (permission-gated AR
states is 5.1).

## Task D — PID auto-detect (Rust)

In vendored ar-drivers: try the known-PID list (0x0424, 0x0432) first; on
NotFound, fall back to any VID `0x3318` device exposing the Air-family HID
interface signature (vendor-specific sensor usage page 0x41 interfaces, per
POC1's enumerate probe) — open it and log prominently which path matched
and the actual PID. Test: works normally; then temporarily drop 0x0432 from
the list in a debug build and confirm the fallback finds the glasses.

## Task E — Docs + uninstall

1. `REPRODUCING.md` at project root: hardware/OS requirements, the PID
   story (symptom NotFound-while-plugged-in → ioreg diagnosis → why PIDs
   differ by firmware → the auto-detect now handling it), vendored patches
   list, build steps both projects, one-time macOS settings (Extended
   Display default, permissions), known macOS-26 quirks (scramble replay,
   one-line summaries pointing at the notes files).
2. Uninstall/factory-reset script (Air feedback #1): removes app, config
   (`~/Library/Application Support/...`), TCC reset command, log files;
   documented in REPRODUCING.md; test it (run, confirm clean, reinstall
   from DMG, first-run wizard appears again).

## Verification — exit criteria

1. Gate 0: ledger recorded, 4J-4 merged.
2. Both projects build clean from the renamed tree; fresh DMG builds as
   Panorama; smoke wear-test (attach, monitors, mirror, recenter) identical
   to pre-rename.
3. Logging: user flips verbosity at runtime and sees it take effect;
   timestamps present; Console.app shows the subsystem; release build
   defaults to info.
4. PID fallback proven (the drop-0x0432 test).
5. Uninstall → reinstall → first-run wizard cycle works.
6. Both repos: clean history, everything committed, merge approved by user.

## Wrap-up

`BETA50_NOTES.md` in the app folder: per-task results, the new log-tag
scheme (5.1's pitch-bug hunt depends on it), rename gotchas hit, exit
criteria table. Merge approval per repo. Remind the user the DMG in dist/
is now stale until rebuilt post-rename (rebuild it as part of criterion 2).
