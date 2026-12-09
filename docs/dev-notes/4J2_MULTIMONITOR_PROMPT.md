# 4J-2 — Multi-monitor: 2–3 virtual monitors in space, WITH arrangement memory
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — spec-driven implementation on a proven architecture.
# Escalate to Fable only if defeated by undocumented OS behavior (document
# findings in the notes file first).

Paste into the Claude Code extension in Xcode (NOT the desktop app).

Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at `ffee793`).
Workflow: feature branch (e.g. `poc-4j2-multimonitor`), merge to main only
after the wear-test passes — the 4J-1 pattern.

READ FIRST:
1. `poc-swift-display/XrealPOC2/POC4I_NOTES.md` — the mirror architecture
   this extends (attach state machine, virtual-display creation,
   normalization rules).
2. `poc-swift-display/XrealPOC2/POC4I_PROBE_NOTES.md` — traps (identity
   persistence probe 9; FB17797423 SCK routing; teardown scoping).
3. `poc-swift-display/XrealPOC2/4J1_NOTES.md` — EventTapController (hotkeys
   extend it, don't duplicate it).
4. `planning/xreal-mac-app-pocs.md` — §"Open design feedback from user"
   (monitors on a virtual wall at fixed depth, X/Y adjustable, per-monitor
   recenter Cmd+K+N idea) and §Ground rules.

## Goal

From one content monitor to 2–3, arranged in 3D space, with **arrangement
memory** — this is a headline requirement, user-stated: *"Id really like
that the monitor arrangement has memory, cuz before I had to rearrange the
monitors every time."* Quit and relaunch must restore every monitor exactly
where the user left it, no manual rearranging, ever.

## Requirements

### 1. Multiple content monitors
- Support 2 minimum, 3 if practical (plan's stated goal). Each is its own
  virtual display with a FIXED distinct identity (serial increments:
  "Xreal Monitor 1/2/3") — identity persistence is what makes macOS
  remember its side of the arrangement (probe 9).
- Each monitor: own SCK stream → own texture → own world-space quad. Reuse
  the existing capture path per-instance; watch per-stream cost (3 streams
  at native HiDPI pixels — if bandwidth forces it, record the tradeoff and
  ask the user: fewer monitors vs lower capture res).
- Default layout for first-ever launch: monitors side by side on the
  virtual wall (same depth, plan's design feedback), small gap, monitor 1
  centered.

### 2. SCK routing re-check (FB17797423)
With compositor + 3 content virtuals live (4 total), verify each stream
delivers ITS display's content at the right size (trivially visible: put a
different-colored full-screen window on each). Record the result — probes
only cleared 2 virtuals on 26.5. If routing breaks at N displays, cap
monitor count at what works and record.

### 3. Monitor selection + positioning (input design)
- Extend EventTapController: Cmd+Option+1/2/3 selects a monitor (visual
  feedback on the quad — e.g. brief border highlight). Selected monitor is
  the target of existing hotkeys: =/- resize, R recenter (this becomes the
  per-monitor recenter — Cmd+K+N idea realized as Cmd+Option+N + R).
- Position adjustment: Cmd+Option+arrows nudge the selected monitor along
  the wall (X/Y in world space, fixed depth per design feedback); hold
  Shift for coarse steps. Confirm the exact key scheme with the user BEFORE
  implementing — one question, their preference wins.

### 4. Arrangement memory (headline)
- Persist per monitor: identity/serial, resolution, world position, scale,
  and global settings (billboard mode, count of monitors) to a config file
  (JSON in `~/Library/Application Support/<app>/` — human-readable helps
  debugging). Save debounced on every change; load at attach; missing/corrupt
  file → defaults, never a crash.
- Restore must survive: quit/relaunch, unplug/replug, and macOS's scramble
  replay (the guardian + fixed identities handle the macOS side; the JSON
  handles the world side).

## Wear-test — exit criteria (user participating)

1. Three (or the supported max) monitors visible in space, each showing its
   own captured content (distinct full-screen windows), all world-locked.
2. Select + move + resize + recenter each monitor independently via hotkeys
   with any app focused.
3. **The memory test:** user arranges monitors to taste → quits → relaunches
   → arrangement identical, zero manual fixes. Then unplug/replug →
   identical again. User verdict verbatim.
4. SCK routing correct at full monitor count (criterion 1 doubles as the
   check; record explicitly).
5. Teardown/quit still restores the real displays exactly as pre-launch,
   now with N virtuals released.
6. No regression: cursor confinement, world-lock quality, frame cadence
   (AV6 callback lines) all as before.

## Wrap-up

Write `poc-swift-display/XrealPOC2/4J2_NOTES.md` (what landed, per-stream
perf numbers, routing result at each N, config file format, per-criterion
results with user quotes, anything 4J-3/4J-4 inherits). Ask the user for
merge approval only after criterion 3 passes.
