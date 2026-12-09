# Beta 5.2a — Distance control (per-monitor depth) + gate 0 (land 4J-4)
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — spec-driven feature on existing machinery.
# ORDER: run this BEFORE the lean-parallax experiment (BETA52X prompt) —
# lean composes on top of per-monitor depth.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project root: `<repo-root>/`.
Swift app: `poc-swift-display/XrealPOC2/` — branch `poc-4j4-packaging` with
an UNCOMMITTED working tree (see gate 0).

READ FIRST: `XrealPOC2/4J4_NOTES.md` (item #4 — the user requested distance
as a real feature during Air field use), `4J2_NOTES.md` (arrangement/wall
model, "fixed comfortable depth" design), `4J3C/4J3D` notes (curve, roll,
face-pitch — depth must compose with all of them).

## Gate 0 — Land 4J-4 (mandatory, ~10 min, before any feature work)

The 4J-4 packaging work (Panorama rename, portability fixes, DMG recipe,
notes) is uncommitted. Commit it on its branch, then ASK THE USER to
approve merging to main with this explicit framing: the formal Part A
ledger is DEFERRED (record that in 4J4_NOTES — "field-validated by daily
use on Studio + Air since 2026-07-11; formal sweep deferred to Beta 5.0/5.1"),
and daily field use stands as informal validation. On approval: merge.
Then branch `beta-5.2a-distance` from main. Do not skip the ask.

Also log a NEW BUG in 4J4_NOTES' backlog (reported 2026-07-13, goes to
5.1): **app unresponsive to glasses connect after ~1 day running idle** —
user left the app running a day (Mac presumably slept), plugged glasses,
app did nothing. Suspected sleep/wake territory (audit AV-3/H6: SCK stream
death, reconfig listener, or timers not surviving wake). If the user saved
/tmp/XrealPOC2.log from that machine, attach its tail to the bug entry.

## Task 0.5 — Replace the POC 4A placeholder (tiny rider, user-reported 2026-07-13)

The bundled test image ("If you can read this comfortably, POC 4A works")
still shows whenever a monitor has no captured frame. Root cause in the
user's field report: **Screen Recording permission not granted** — the
capture never started and the fallback texture showed forever, with no
explanation. Replace with a state-aware placeholder (neutral dark panel +
text via the toast/overlay rendering), minimum three states:
- **No Screen Recording permission** → "Screen Recording permission
  required — approve in System Settings → Privacy" (detect via
  `CGPreflightScreenCaptureAccess()` / stream-start failure).
- **Calibrating/adjusting** → "Adjusting…" (check whether 4J-3g's progress
  border already covers this; fix only the gap).
- **Waiting for capture** (stream starting/restarting) → "Connecting…".
Keep the old POC 4A image behind a debug flag only; never in release.
(The FULL permission-gated state machine — wizard re-entry, live re-checks —
stays in 5.1; this rider is only about never showing a meaningless texture.)

## Task 0.6 — Head-locked recenter overlay (tiny rider, user-requested 2026-07-13)

During recenter (wall ⌘⌥R and per-monitor), show a HEAD-LOCKED message —
rendered in view space, stuck to the user's gaze, on top of ALL monitors:
"Hold still — adjusting…" (then brief "Done"). The 4J-3c toast exists but
is evidently missable during recenter; a recenter overlay must not be
anchored to the world that's about to move. Reuse it for the calibration
gate at startup if cheap (same "don't move" semantics). Keep it minimal —
dimmed strip or centered pill, no full-screen blackout.

## Feature — per-monitor distance (user's "put them farther or closer")

Design (consistent with the plan's wall model):
1. Per-monitor depth value, persisted in ArrangementStore (+ layout slots),
   schema bump with tolerant decode as usual. Default = current wall depth,
   so existing arrangements are unchanged.
2. Range/clamp: pick sane bounds (e.g. 0.5×–3× default depth). IMPORTANT
   UX: moving a monitor farther should keep its APPARENT size by default
   (scale world size proportionally with depth — angular size constant;
   this is what "farther" means to a user, more depth without shrinking) —
   BUT expose the raw behavior too. Propose to the user at wear-test:
   default = constant apparent size, modifier = pure depth (shrinks).
   Their verdict decides the default; record it.
3. Controls, all via the command layer:
   - Move Mode: add depth to the interaction — suggest Shift+scroll (plain
     scroll stays resize) or +/- keys while in Move Mode; confirm with user.
   - Hotkeys outside Move Mode: suggest ⌘⌥, / ⌘⌥. (closer/farther) on the
     selected monitor; confirm.
   - Settings → Displays: depth stepper per monitor + reset-to-default.
4. Composition checks: depth must compose correctly with curve (curvature
   radius follows depth), face-pitch (recomputed from new position),
   billboard modes, wall recenter (rigid transform preserves relative
   depths), gaze-centered recenter (lands at the monitor's OWN depth —
   4J-3g behavior, now per-monitor).
5. Identify overlay + toasts: show depth briefly when it changes (e.g.
   "Monitor 2 — 1.4× distance").

## Wear-test — exit criteria

1. Gate 0: 4J-4 merged (user-approved), bug logged.
2. Push a monitor farther/closer via all three control surfaces; apparent-
   size behavior matches the user's chosen default; readable at range ends.
3. Depth persists across relaunch + glasses replug; layout slots capture it.
4. Composition: curved monitor at 2× depth renders sanely; recenter (wall +
   monitor) preserves depths; face-pitch correct at off-center + depth.
5. No regression: Move Mode, resize, roll, portrait, mirror-source monitors
   (depth applies to them too — verify).
6. User verdict verbatim.

## Wrap-up

`BETA52A_NOTES.md` (app folder): gate-0 record, chosen control scheme +
apparent-size default (user-decided), per-criterion results, schema change.
Merge approval after wear-test. Then the user runs the lean-parallax
experiment (BETA52X prompt, model FABLE) on top.
