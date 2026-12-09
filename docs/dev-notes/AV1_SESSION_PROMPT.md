# Session: Rust commit + POC 4H closure + AV-1 — Prompt for Xcode Claude Code Extension

Paste into the Claude Code extension in Xcode (NOT the desktop app).

---

## Context

Project: `<repo-root>/`.
Swift app: `poc-swift-display/XrealPOC2/` (git repo, clean at `046ef15`).
Rust driver: `poc-rust-drivers/` (git repo, has uncommitted work).

Read first:
1. `planning/xreal-mac-app-pocs.md` — §"Current active work", §"Audit-Verification track (AV)" (rules + AV-1), §"FIX-1"
2. `poc-swift-display/XrealPOC2/FIX1_NOTES.md` — last session's results
3. `CODE_AUDIT_2026-07-01.md` — findings C1, C2, C3, H1 (full detail)

## Standing rules

- Commits only with explicit user approval — EXCEPT part A below, which the
  user has already pre-approved via the planning session.
- AV-track rules apply (plan §AV): reproduce first, check intent second, one
  notes file, don't fix ghosts.
- Stay in scope: parts A–C only. No POC 4I work.

## Part A — Rust repo commit (pre-approved by user 2026-07-06)

In `poc-rust-drivers/`: review `git diff` briefly (sanity, not re-audit), then
commit the modified `include/xreal_imu.h`, `src/lib.rs`, `src/runner.rs` and
untracked `POC4F_DISPLAY_MODE_RUST.md`, `src/bin/display-mode-test.rs` with a
message like: "POC 4F: xreal_set_display_mode FFI + command channel refactor +
display-mode test bin". Also, in the Swift repo, add `default.profraw` to
`.gitignore` (currently untracked noise) — include in the part-C commit.

## Part B — POC 4H formal closure (~5 minutes, user wearing/near glasses)

Capture already engaged on every FIX-1 cycle, but the headline exit criteria
were never recorded. With the app running and attached:

1. Open System Settings → Displays: the glasses must NOT appear.
2. Try to move the cursor onto the glasses: it must NOT be able to enter.
3. Confirm other apps can't see the glasses display (e.g. a window-manager's
   display list, or Cmd+Shift+5 screen-record target list).

Write `poc-swift-display/XrealPOC2/POC4H_NOTES.md`: state that implementation
happened in a prior undocumented session (commit `046ef15`), reference FIX-1
cycles as capture-engagement evidence, record the three checks above, verdict
PASSED/FAILED against the exit criteria. Keep it short; this is closure
paperwork, not a new investigation.

## Part C — AV-1: "tracking dies silently or crashes" (audit C1, C2, C3, H1)

Verify-then-fix. Evidence from FIX-1/4H sessions may have already fixed or
disproven some of these — check code state first, then probe.

### Probes (user participates)

1. **C1 — SBS-at-launch IMU wiring** (`AppDelegate.swift:249`-area, audit says
   IMU never reaches the renderer when glasses are already in SBS at cold
   launch). FIX-1 cycle 1 was exactly this scenario and "PASSED," but head
   tracking was not explicitly checked. Probe: cold-launch with SBS already
   on → does the floating monitor world-lock when the user turns their head?
   If yes, find what changed since the audit and record it; if no, apply the
   audit C1 fix (explicit `gameViewController` reference instead of
   `NSApp.windows.first` spelunking).
2. **C2 — IMU thread dies on 250 ms timeout** (`runner.rs:176-179`, any
   `read_event` error including `PacketTimeout` kills the reader thread
   forever; frozen orientation with rc=0). Probe: with the app running and
   tracking, fold the glasses flat on the desk ~1 min, unfold, put on → does
   tracking resume? If frozen: fix per audit (continue on `PacketTimeout`
   with a consecutive-timeout cap; only real disconnects fatal).
3. **C3 — fatalError on unplug** (`XrealIMU.swift:36,60`). FIX-1 notes say
   unplug now tears down cleanly ("app correctly disappears entirely"), which
   suggests this path is survived in practice — but the `fatalError` lines
   may still be there as a landmine. Probe: unplug mid-session 2–3 times,
   varying timing (during active head motion, during idle). If any crash, or
   if the fatalError code is still reachable, apply the audit fix (return
   nil + log for all non-zero codes).
4. **H1 — staleness/health signal in the FFI** (design gap, not a probe):
   after C2's outcome, if Swift still cannot distinguish "tracking alive"
   from "stream stalled," add it: store sample timestamp in the Rust
   `Snapshot`, expose `xreal_get_status()` (or extend the getter) returning
   sample age + thread-alive; Swift logs/reacts on staleness. If C2's fix
   plus existing teardown paths already cover every real scenario the user
   can produce, it is acceptable to close H1 as "deferred until a scenario
   needs it" — record the reasoning.

### Exit criterion (from the plan)

All three probes end in graceful behavior — tracking works at SBS-cold-launch,
resumes after fold/unfold, and survives unplug without crash — and either
Swift can detect a dead IMU stream or H1 is explicitly deferred with
reasoning.

## Wrap-up

Write `poc-swift-display/XrealPOC2/AV1_NOTES.md`: per-probe result
(reproduced? deliberate? fixed? closed-as-ghost?), code changes made, exit
criterion verdict. If Rust code changed, rebuild the dylib and confirm the
app still builds/runs. Then ASK THE USER whether to commit parts B/C work
(suggest separate commits: docs vs code), and only commit on approval.
