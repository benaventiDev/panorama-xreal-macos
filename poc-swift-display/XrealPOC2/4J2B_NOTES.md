# POC 4J-2b — Remember the macOS-side arrangement of the virtual monitors

Date: 2026-07-07. Base commit `4cb02ba` (4J-2 merged). Branch:
`poc-4j2b-macos-arrangement`.

Status: **Implemented, builds clean. Awaiting wear-test (criterion 1 gates
merge).**

## Problem (user-reported after 4J-2)

The AR arrangement memory works ("they are in the same place I put them"),
but the **System Settings → Displays** layout did not: *"the arrangement in
the glasses worked but not in system → displays and I have to rearrange them
there every time I start the app."*

Root cause (4J2_NOTES follow-up): the attach park step placed the content
monitors side-by-side in a fixed order with `.permanently` on EVERY attach,
overwriting whatever desktop arrangement the user had dragged together in
System Settings last session. Probe 9 proved macOS *would* remember a virtual
display's origin keyed to its fixed identity — we were clobbering it each
launch.

## Fix — the macOS desktop origins become part of the remembered arrangement

### Schema (`ArrangementStore.swift`, `arrangement.json`) — v1 → **v2**

Per-monitor and compositor desktop origins, all optional so a v1 file (or a
never-seen monitor) decodes with them absent → nil → park (first-run
behavior). No explicit migration code needed — synthesized `Decodable` uses
`decodeIfPresent` for optionals.

| Field | Where | Meaning |
|---|---|---|
| `macOSOriginX` / `macOSOriginY` | `MonitorConfig` (per monitor) | CG global-point desktop origin the user last left this monitor at. nil = park side-by-side. |
| `compositorOriginX` / `compositorOriginY` | `Arrangement` | The compositor's parked desktop origin. nil = park in the far corner. |

`version` is now `2`. Loading is tolerant of both; the file is rewritten as
v2 on the next save.

### At attach — restore-or-park (`parkVirtualDisplays`)

Same single `.permanently` transaction, same per-display rc discipline. Per
content monitor:
- **Has a saved origin** → `CGConfigureDisplayOrigin` back to it (RESTORE).
- **No saved origin** (first appearance) → parked side-by-side right of the
  real displays, ordered left→right by AR world x (unchanged first-run UX).
- **Sanity clamp:** a saved origin whose rect would overlap a real display's
  rect (stale layout after the desk changed) falls back to parking that one
  monitor and logs it — never fails attach over a bad restore.

The compositor restores its saved parked origin, else parks in the far
corner (Y-offset 1440, corner-diagonal non-adjacency — the 4J-1 cursor
mitigation is untouched).

After the transaction settles (`guardianSettleDelay + 0.2`), the code reads
back where every display *actually* landed and saves those origins
(`captureAndSaveMacOSOrigins`, reason `post-park settle`) — so freshly-parked
monitors get a saved origin, and CG's nearest-non-overlapping nudges are
captured accurately.

### Capturing a user rearrangement (`captureUserRearrangementIfNeeded`)

Hooked at the **tail** of the reconfig callback, *after* `attachToGlasses()`
has run its guardian. When a `.movedFlag` fires for one of OUR virtual
displays and:
- the mirror path is fully live (`renderWindow != nil && mirrorConfigured &&
  virtualsParked`), and
- no guardian transaction is settling (`!guardianInFlight`), and
- no park/restore transaction of ours is settling (`!originWriteInFlight`)

…then the move is user intent → save the new desktop origins (debounced 0.4 s,
same as the AR-side saves).

**Scramble-replay safety:** a scramble burst on replug makes the guardian
submit a fix, which sets `guardianInFlight` inside `attachToGlasses()`. Because
the capture check runs *after* attach and bails on `guardianInFlight`, those
events are never mistaken for user intent — they get corrected, not saved.

### New latches / backstops

- `originWriteInFlight` — mirrors `guardianInFlight`; true while our own
  park/restore transaction's `.moved` events settle so they aren't read back
  as a user drag. Cleared on a timer.
- `parkAttempts` / `parkAttemptsMax` (3) — if a stale saved origin makes park
  keep failing, the saved origins are dropped and the monitors are parked
  fresh, so attach can never loop forever over a bad restore.

### Save-path preservation

`scheduleArrangementSave` (AR-side nudge/resize) now carries the macOS origins
through untouched — a world-side save no longer wipes the desktop origins, and
vice-versa (`captureAndSaveMacOSOrigins` preserves x/y/z/scale). Both savers
read+write the single in-memory `arrangement` on the main thread. `flush` at
teardown/quit persists whichever was latest.

## Wear-test — exit criteria & results

| # | Criterion | Result | Notes |
|---|---|---|---|
| 1 | Arrange in System Settings → quit → relaunch → desktop arrangement identical, zero manual fixes (+ unplug/replug) | PENDING | user verdict verbatim |
| 2 | Rearrange mid-session → quit → relaunch → NEW arrangement restored | PENDING | |
| 3 | First-run: delete/rename `arrangement.json` → monitors park side-by-side as today | PENDING | |
| 4 | Scramble replay still corrected by guardian, does NOT pollute saved origins (check `arrangement.json` after a replug cycle) | PENDING | |
| 5 | No regression: AR memory, cursor confinement (compositor still corner-parked/non-adjacent), window dragging onto each monitor | PENDING | |

Log: `/tmp/XrealPOC2.log`. New `POC4J[config]` lines: `saved macOS desktop
origins (...)`, `RESTORE desktop origin`, overlap-clamp fallbacks, and the
convergence-backstop drop. `arrangement.json` now carries `macOSOriginX/Y`
per monitor + `compositorOriginX/Y`.

## What 4J-3 / 4J-4 inherit

- The desktop origins are remembered per fixed identity; adding a 4th monitor
  or changing resolution keeps the existing monitors' origins and parks the
  new one (then saves where it lands).
- No GUI for the desktop layout — it's whatever the user drags in System
  Settings, now persisted. First-run wizard (already a 4J-3 item) should still
  explain why the extra monitors appear there.
