# 4J-4 — Packaging: pre-flight sweep + dylib fix + ad-hoc DMG for the MacBook Air
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — build engineering + checklist verification, all diagnosed.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at `efa2a09`),
Rust dylib `poc-rust-drivers/`.
Feature branch + merge-after-verification.

READ FIRST:
1. `planning/xreal-mac-app-pocs.md` §"Packaging decisions" + §"Current
   active work" (the verification-debt paragraph — it is part of this
   session's scope).
2. `CODE_AUDIT_2026-07-01.md` item M3 (dylib load-path diagnosis).
3. `XrealPOC2/4J3C_NOTES.md` + `4J3D_NOTES.md` — the pending criteria this
   session must close.

Context: app is feature-complete for v0. Target: user's MacBook Air (their
daily machine; this Mac Studio is the dev box). No paid Apple Developer
account → ad-hoc signing, personal use, right-click→Open once.

## Part A — Pre-flight regression sweep (settle the rolled-forward debt)

One systematic wear-test pass closing EVERY pending item (record each in
the notes; this is the ship-gate):
1. Mirror source persists across relaunch; explicit mirror→own works.
2. Unplug a mirrored source display → auto-revert to own + toast; replug →
   re-selectable.
3. Fine roll: persists across relaunch; composes with billboard toggle,
   recenter, curve, portrait (no wall skew).
4. General regression: layout slots (save/apply/switch incl. portrait +
   curved + mirror combos), arrangement memory both sides, Move Mode,
   identify overlay, wall + monitor recenter, glasses unplug/replug,
   simulated clamshell (unplug both real displays) and back, live
   resolution change, quit → displays exactly pre-launch.
Any FAIL: fix if small, else record + ask the user whether it blocks
shipping.

## Part B — Dylib embedding fix (audit M3 — mandatory, currently breaks any
other machine)

1. Diagnose first, on the built product: `otool -D` on the dylib, `otool -L`
   on the app binary — confirm (or refute) that the app resolves the dylib
   via an absolute build-tree path rather than `@rpath` into
   `Contents/Frameworks`.
2. Fix: cargo build emits `LC_ID_DYLIB` = `@rpath/libxreal_imu.dylib`
   (link-arg or `install_name_tool -id` in the Run Script phase); app links
   against that; embed + sign step copies it into `Contents/Frameworks`.
3. Make project paths portable: replace the absolute `~/...`
   paths in the pbxproj (header/library search paths, Run Script) with
   `$(SRCROOT)`-relative equivalents.
4. Proof: build, then RENAME `poc-rust-drivers/target` temporarily and
   launch the built app — it must run fully (IMU live). Restore after.

## Part C — App identity + DMG

1. Identity pass (keep it light): app name (ask the user — "XrealPOC2" is
   not a product name; suggest 2-3 options), bundle identifier, version
   1.0.0, minimum macOS = 26.0, LSUIElement already set. Icon: simple
   placeholder is fine (ask user if they have one; else generate a plain
   glasses glyph programmatically — 10 minutes max, not a design project).
2. Release build, ad-hoc signed (`codesign --force --deep -s -` or per-
   component if --deep misbehaves with the embedded dylib — verify with
   `codesign -v --deep --strict` and `spctl -a` (expect spctl rejection =
   normal for ad-hoc; document the right-click→Open flow)).
3. DMG: `hdiutil` with the .app + Applications symlink. Name it with
   version.
4. Fresh-machine simulation ON THIS MAC as far as possible: new macOS user
   account (or at minimum `tccutil reset` for the app's bundle ID +
   deleted config): install from the DMG to /Applications, right-click→
   Open, walk the ENTIRE first-run flow (permissions checklist → glasses →
   Monitor 1 → tutorial). This also finally exercises 4J-3b's first-run
   for real.

## Part D — Air handoff checklist (written, not executed — the user installs)

Write into the notes a step-by-step install checklist for the MacBook Air:
macOS version check (must be 26.x — if the Air is on something else, STOP
and report; the virtual-display private API is verified on 26.5 only),
copy DMG, right-click→Open, permission grants, one-time "Extended Display"
setting, first clamshell test (on power!), and what to capture in
/tmp/XrealPOC2.log if anything misbehaves (the planning session reads it).

## Wrap-up

`XrealPOC2/4J4_NOTES.md`: part A results per item (the debt ledger, finally
closed), part B before/after otool evidence + moved-build-tree proof,
part C artifacts (DMG path, signing output, first-run walk results), part D
checklist. Merge approval after A–C pass. The DMG itself: leave in a
`dist/` folder at the project root (gitignore it; the recipe in the notes
is what's versioned).
