# 4J-2b — Remember the macOS-side arrangement of virtual monitors
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — small, well-diagnosed fix on the existing config machinery.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at `4cb02ba`).
Feature branch + merge-after-wear-test, as usual.

READ FIRST: `poc-swift-display/XrealPOC2/4J2_NOTES.md` (§park logic, the
"macOS-side layout" follow-up near the end, ArrangementStore), and
`POC4I_PROBE_NOTES.md` probe 9 (identity-keyed persistence).

## Problem (user-reported after 4J-2)

AR arrangement memory works ("they are in the same place I put them"), but
the **System Settings → Displays** layout does not: *"the arrangement in
the glasses worked but not in system → displays and I have to rearrange
them there every time I start the app."*

Root cause (already known, 4J2_NOTES follow-up): the attach flow's park
step places content monitors side-by-side in a fixed order with
`.permanently` on EVERY attach — overwriting whatever desktop arrangement
the user dragged together in System Settings last session.

## Fix

Make the macOS-side origins part of the remembered arrangement:

1. **Extend `ArrangementStore`** (`arrangement.json`): per monitor identity,
   add the macOS desktop origin (and the compositor's parked origin while
   at it). Version the schema; older files without the field → park as
   today (first-run behavior).
2. **At attach:** monitors WITH a saved macOS origin get that origin applied
   instead of being parked; monitors without one (first ever appearance)
   get parked as today, and their parked origin is then saved. Same single
   transaction, same rc-checking discipline.
3. **Capture user rearrangement:** when a display-reconfig event moves one
   of OUR virtual displays and we didn't cause it (guardian/attach not in
   flight — the `guardianInFlight`-style latch pattern), treat it as user
   intent and save the new origins (debounced, same as AR-side saves).
   Scramble-replay events that the guardian is about to correct must NOT be
   saved as intent — order the check after guardian normalization settles.
4. **Sanity clamp on restore:** if a saved origin would overlap a real
   display's rect or macOS rejects it, fall back to parking that monitor
   (log it) — never fail attach over a stale origin.

## Wear-test — exit criteria

1. Arrange the virtual monitors in System Settings → Displays to taste →
   quit → relaunch → **desktop arrangement identical, zero manual fixes**
   (user verdict verbatim). Repeat with unplug/replug.
2. Rearrange in System Settings mid-session → quit → relaunch → the NEW
   arrangement is restored.
3. First-run behavior unchanged (delete/rename `arrangement.json`, launch:
   monitors park side-by-side as today).
4. Scramble replay still corrected by the guardian and does NOT pollute the
   saved origins (check `arrangement.json` after a replug cycle).
5. No regression: AR arrangement memory, cursor confinement (compositor
   still non-adjacent/corner-parked), window dragging onto each monitor.

## Wrap-up

`poc-swift-display/XrealPOC2/4J2B_NOTES.md` with per-criterion results +
schema change; ask for merge approval after criterion 1 passes.
