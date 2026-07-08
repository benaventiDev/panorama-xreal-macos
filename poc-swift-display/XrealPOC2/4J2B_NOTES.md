# POC 4J-2b — Remember the macOS-side arrangement of the virtual monitors

Date: 2026-07-07. Base commit `4cb02ba` (4J-2 merged). Branch:
`poc-4j2b-macos-arrangement`.

Status: **DONE — wear-test PASSED criteria 1–4 (user-confirmed 2026-07-07:
"I cant belive it it worked", "it still works" after unplug/replug, first-run
"side by side like the initial setting", layout restored "back as before").
Criterion 5 informally covered (in use all session). Merged to main.**

### First-run test operational note

The world-side AR layout and the macOS desktop origins share ONE file
(`arrangement.json`). Renaming it away for the first-run test therefore resets
BOTH sides to default — the glasses show the default wall too, not just System
Settings. That's correct, not a regression. Restoring the file brings both
back. (Surfaced during the wear-test: user saw the glasses on default during
criterion 3 and flagged it; confirmed expected.)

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
| 1 | Arrange in System Settings → quit → relaunch → desktop arrangement identical, zero manual fixes (+ unplug/replug) | **PASS** | *"I cant belive it it worked the system settings is the same as I left it."* Relaunch log: `loaded arrangement (v2)` + 3× `RESTORE desktop origin` rc=0. Unplug/replug: *"it still works"* — teardown, guardian fired 3× on the scramble replay, then 3× `RESTORE desktop origin` rc=0 on fresh display IDs. |
| 2 | Rearrange mid-session → quit → relaunch → NEW arrangement restored | **PASS** | Live drag captured incrementally (`saved macOS desktop origins (user rearrange ...)` trail ending at −3862,1440 / −2560,0 / −5120,0), then restored exactly on relaunch. |
| 3 | First-run: delete/rename `arrangement.json` → monitors park side-by-side as today | **PASS** | Renamed the file away, relaunched: *"both in the lense and in settings are side by side like the initial setting."* Log: `no saved arrangement — using defaults` + plain side-by-side `park: content` origins, no `RESTORE`. |
| 4 | Scramble replay still corrected by guardian, does NOT pollute saved origins (check `arrangement.json` after a replug cycle) | **PASS** | After the replug cycle (guardian fixed mirrorSlaves/staleModes 3×), `arrangement.json` was byte-for-byte unchanged — no `user rearrange` capture fired during the scramble. |
| 5 | No regression: AR memory, cursor confinement (compositor still corner-parked/non-adjacent), window dragging onto each monitor | INFORMAL PASS | In use throughout the multi-relaunch/replug session — AR arrangement restored every time, compositor still corner-parked (offset Y in the restore/park paths), no cursor or drag anomalies reported. |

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
