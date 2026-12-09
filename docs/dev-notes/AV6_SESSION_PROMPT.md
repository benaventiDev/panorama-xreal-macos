# AV-6 — Presentation-time measurement — Prompt for Xcode Claude Code Extension

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Small, focused session. Read `planning/xreal-mac-app-pocs.md` §AV rules +
§AV-6, and `CODE_AUDIT_2026-07-01.md` improvement 1 (and 3 for part B).

Project: `<repo-root>/`,
Swift app in `poc-swift-display/XrealPOC2/` (repo clean at `db438c7`).

## Standing rules

- Commits only with explicit user approval, at the end.
- Scope: parts A and B only. No 4I work, no other audit items.

## Why this matters

macOS 26 Tahoe has a reported OS bug that can halve effective frame rates
for precise presentation timing on Apple Silicon (confirmed 26.0–26.2; this
Mac is on 26.3.x, status unknown). The current `POC4H[timing]` collector
(`GameViewController.swift`) timestamps `draw(in:)` entry with
`CFAbsoluteTimeGetCurrent()` — CPU callback cadence on a wall clock. That
cannot detect the bug: callbacks can tick at 60 Hz while actual glass
presentation is late or dropping to 30 Hz. All future 4I smoothness
judgments depend on this data being real.

## Part A — Measure actual presentation

1. In the render path, register `drawable.addPresentedHandler` per frame and
   record `drawable.presentedTime` deltas; use `CACurrentMediaTime()` /
   mach time for any CPU-side intervals (never wall clock).
2. Report periodically (reuse the existing `POC4H[timing]` log style, rename
   prefix to `AV6[timing]`): mean/median/p95 presented-interval, distribution
   buckets (e.g. ~16.7 ms / ~33 ms / other), dropped-frame count, and the
   old callback-interval numbers side by side for comparison.
3. Keep overhead negligible (no per-frame allocations in the handler; ring
   buffer + periodic summary).

## Part B — Read the verdict with the user (wear test, ~5 min)

Run the app normally (glasses on, capture live, some head motion, some
full-screen video on the captured screen for load):

- If presented intervals sit at ~16.7 ms: **Tahoe bug NOT present** on this
  machine/OS — record it, big relief for 4I.
- If they sit at ~33 ms while callbacks claim 60 Hz: **bug present** —
  record the evidence; do NOT attempt workarounds this session (that
  becomes its own plan item).
- Anything else (bimodal, load-dependent): record the distribution and
  conditions; judgment call deferred to the planning session.

Optional ride-along (audit improvement 3), ONLY if part B shows a stable,
trustworthy measurement AND the change is small: derive the renderer's
prediction horizon (`predictionAheadMs`, currently hardcoded 20.0) from the
measured presented interval + pipeline latency instead of a constant. If in
any doubt, skip — note it for later. A wrong prediction horizon is worse
than a fixed one.

## Wrap-up

Write `poc-swift-display/XrealPOC2/AV6_NOTES.md`: what was implemented, the
measured numbers (paste representative log lines), the Tahoe verdict for
this machine, whether the prediction ride-along was done or skipped and why.
Update nothing else. Ask the user for commit approval.

Exit criterion: timing logs reflect actual glass presentation intervals, and
we have a recorded yes/no/mixed verdict on the Tahoe bug for this machine.
