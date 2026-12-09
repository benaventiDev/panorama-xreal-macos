# 4J-3c — Zero-real-display (clamshell) handling + per-monitor mirror source
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — both features are designed; implementation on proven machinery.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at 4J-3b's merge).
Feature branch + merge-after-wear-test.

READ FIRST:
1. `XrealPOC2/4J3B_NOTES.md` §"Proposed follow-up POC (raised by user
   2026-07-09)" — the session's own analysis of this request. Its
   conclusion (macOS mirror sets fight the guardian) stands; this prompt
   implements the two guardian-friendly designs below instead.
2. `4J2B_NOTES.md` + `FIX1_NOTES.md` — guardian + arrangement machinery.
3. `planning/xreal-mac-app-pocs.md` §Ground rules.

## Feature A — Zero-real-display handling (clamshell prep)

User use case: MacBook Air, lid closed, desktop lands in the glasses.
Mechanism: when the last real display leaves the topology, macOS promotes a
new main — our job is to make that promotion land well and reverse cleanly.

1. Guardian: `intendedMainDisplay` currently assumes a largest-real-display
   exists. New rule: zero real displays online → intended main = content
   virtual #1 (origin 0,0); glasses↔compositor mirror and all content
   virtuals stay exactly as they are. No parking changes for virtuals in
   this state (there are no real rects to avoid).
2. Real display(s) return (lid opens / monitor replugged): restore the
   previous intended main (remember which real display was main before the
   transition), re-run normal normalization. The scramble replay WILL fire
   on these transitions — the standing repair loop handles it, but verify.
3. Sleep prevention: while attached AND zero real displays, hold an
   `IOPMAssertion` (prevent-display-sleep / system-sleep) so the closed-lid
   Mac keeps compositing; release it whenever a real display is present or
   on teardown. Log both edges.
4. Probe as part of this session (assumption we've learned not to trust):
   with ONLY virtuals + glasses in the topology, confirm SCK streams keep
   delivering and the render loop keeps pacing (note what MTKView paces to
   when "main" is a virtual — relevant to PACE-1, record, don't fix).

## Feature B — Per-monitor mirror source (capture retargeting)

User ask (verbatim): "allow me to mirror a display if desired."
Design: NOT a macOS mirror set. Each AR monitor gets a capture SOURCE:
- `own` (default): its content virtual display, exactly as today.
- `mirror(<real display>)`: the monitor's SCK stream targets that real
  display instead. The monitor's own virtual display is released while
  mirroring (or not created), so no wasted display slot — switching back
  recreates it through the normal attach machinery.

1. Source is per-monitor state in ArrangementStore (and layout slots),
   restored like everything else. If a saved mirror source is absent at
   restore, fall back to `own` and log.
2. UI: Settings → Displays, per-monitor row gains "Source:" dropdown —
   "Extended desktop (own)" + one entry per REAL display (name them by
   product name). Exclude ALL our virtuals and the glasses/compositor from
   the source list (capturing the compositor = feedback loop; hard-exclude
   by vendor/product fingerprint). Also expose in the menu-bar monitor
   submenu if trivial.
3. Runtime source changes go through the command layer; stream restart uses
   the per-monitor stream lifecycle from 4J-2.
4. Fallback rule: if a mirrored monitor's source display disappears
   (unplug/lid close), auto-revert that monitor to `own` (recreate its
   virtual), log + brief AR toast if the identify-overlay machinery makes
   that cheap. When A and B interact (lid closes while a monitor mirrors
   the built-in): monitor reverts to own, then A's promotion may make it
   main — the desktop follows into the glasses. That combined behavior is
   the user's actual MacBook use case; make it seamless.

## Wear-test — exit criteria (on the Mac Studio; Air validation comes after packaging)

1. **A, simulated clamshell:** while attached with 2–3 monitors up, unplug
   BOTH real displays → desktop/menu bar appear on Xreal Monitor 1 in the
   glasses within a few seconds, streams keep flowing, no crash, cursor
   confinement still sane. Replug LG → LG is main again, arrangement
   restored, zero manual fixes. Repeat twice.
2. **B:** set Monitor 2's source to the LG → Monitor 2 shows the live LG
   desktop (cursor visible when it's over there). Switch back to own →
   extended desktop returns, arrangement/windows intact. Persists across
   relaunch. Excluded sources (virtuals, compositor) do NOT appear in the
   dropdown.
3. **A+B combined:** Monitor 2 mirrors the LG; unplug the LG → Monitor 2
   auto-reverts to own; replug → can re-select mirror. No guardian fights
   (watch the log for normalization loops).
4. No regression: layouts, arrangement memory (both sides), Move Mode,
   identify overlay, unplug/replug of glasses.
5. User verdict verbatim on both features.

## Wrap-up

Notes at `XrealPOC2/4J3C_NOTES.md` (match 4J-3b's location): per-criterion
results, the probe-4 finding (pacing/SCK with virtual-only topology — PACE-1
input), what the Air validation session must re-test (real lid close, power
states). Merge approval after wear-test.
