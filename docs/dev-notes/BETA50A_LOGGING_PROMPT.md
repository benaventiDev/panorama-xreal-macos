# Beta 5.0a — Logging overhaul (sliced out of Beta 5.0 Foundation)

**Run this with: Opus.** Housekeeping + build engineering; all decisions are
already made in the plan. No research needed.

**Environment:** run in the **Claude Code extension inside Xcode** (needs to
build, run `git`, and drive a short wear-test). Not a sandboxed desktop session.

**Why this is its own session:** Beta 5.0 Foundation was deferred twice because
one session bundled too much wear-testing at once. Per the order agreed with the
user on 2026-07-25 ("bugs → logging → features"), **only the logging work is
pulled forward**, because it is cheap, low-wear-test-burden, and is the hard
dependency for diagnosing two open wake-path bugs. Everything else in Beta 5.0
stays deferred — see "Explicitly NOT in this session" below.

---

## Paths

**Project root:** `<repo-root>/`
**Swift app:** `<repo-root>/poc-swift-display/XrealPOC2/`

**Read first:**

1. `<repo-root>/BETA50_FOUNDATION_PROMPT.md`
   — **Task B** (logging overhaul) and **Task C** (dev/prod log-level defaults)
   are your scope. Read the rest only to know what you must *not* touch.
2. `<repo-root>/planning/xreal-mac-app-pocs.md`
   — §BETA 5: the agreed order, and the two open wake-path items this logging
   must serve (the 07-13 sleep/wake unresponsiveness bug, and the 07-25
   reference/recenter observation).
3. `<repo-root>/poc-swift-display/XrealPOC2/FIX1_NOTES.md`
   — the **stdout-hang postmortem**. Load-bearing lesson: never block a thread
   on logging. Whatever you build must keep that property.
4. `<repo-root>/poc-swift-display/XrealPOC2/FIX2_NOTES.md`
   — most recent session; note its `[occlusion]` debug log, which must survive
   the migration as a debug-level line.

**Write your findings to:**
`<repo-root>/poc-swift-display/XrealPOC2/BETA50A_NOTES.md`

**Base:** `main` @ `704bebf` (clean tree, FIX-2 merged). Work on a branch
`beta-5.0a-logging`. Beta 5.0's "gate 0" (settle + merge 4J-4) is **already
done** — ignore it.

---

## Scope

### Task B — Logging overhaul (Air feedback #10, the user's "Spring Boot" ask)

Replace the ad-hoc `poc4jLog` / `poc4iLog` / `pocEmit` family with one logging
wrapper (swift-log, or `os.Logger` plus a custom file sink — your choice, state
the reason in one line):

- **Levels:** debug / info / warn / error.
- **Categories per subsystem**, preserving grep-ability. At minimum:
  topology, mirror, capture, attach, tracking, config. Existing prefixes
  (`POC4J`, `POC4I`, `FIX1`, `AV6`, `[occlusion]`) map onto these.
- **Every line carries a wall-clock timestamp `HH:MM:SS.mmm`**, with the full
  date in a file header. This is the single most important requirement — both
  open bugs are "it broke after being idle overnight," and without dates and
  wall-clock times the logs can't be correlated with a sleep/wake event.
- **Sinks:** a file sink plus unified logging so Console.app works.
- **Never block.** Async queue for the file sink, per the FIX-1 postmortem.
- **Runtime verbosity toggle:** reachable from the menu bar and from Settings
  (About tab), persisted across launches.
- **Delete no log calls.** Every existing line maps to a level; chatty
  per-frame output becomes debug.

### Task C — Dev/prod defaults (build-split half only)

Debug builds default to `debug` level ("the more logs the better"). Release
builds default to `info`. Nothing else from Air feedback #3 — permission-gated
AR states belong to 5.1.

### Task W — Wake-path instrumentation (small, and the reason this slice exists)

Keep this tight; it is not a bug fix, only the instrumentation needed so the
next session can diagnose without guessing:

1. **Log sleep and wake notifications** (`NSWorkspace.willSleepNotification` /
   `didWakeNotification`, and screen sleep/wake if cheap) at info level, with
   timestamps. This is what lets us line up a failure with an overnight sleep.
2. **Log the reference-orientation capture** in `Renderer.swift`: when
   `referenceQuaternion` is latched, log the quaternion, and whether it was the
   **stability gate** or the **`recenterTimeout` (2.5 s) escape hatch** that
   fired. The 07-25 observation hypothesises that glasses resting motionless on
   a table pass the stability gate instantly and latch a face-down pose as the
   head reference; this log is what will confirm or kill that hypothesis.

Do **not** attempt to fix either wake-path bug in this session. Instrument only.

---

## Explicitly NOT in this session

- **No renames.** The Xcode project/target/scheme stay `XrealPOC2`; the Rust
  folder stays `poc-rust-drivers`. Beta 5.0 Task A is still deferred.
- Keep the log file path as it is today (`/tmp/XrealPOC2.log`), but put it
  behind **one constant** so the later rename to `Panorama.log` is a one-line
  change. Note that constant's location in your notes.
- No PID auto-detect (Task D), no `REPRODUCING.md`, no uninstall script
  (Task E), no features, no first-run work.

---

## Must not regress

- App launches, attaches to the glasses, and renders as it does today.
- FIX-2's occlusion ordering and its `[occlusion]` diagnostic still work.
- No logging call site is silently lost in the migration.
- No thread ever blocks on a log write (FIX-1 lesson).
- The 6 unit tests in `XrealPOC2Tests` still build and pass — note that this
  target was only just un-orphaned in FIX-2, so if the logger touches anything
  it imports, re-run `xcodebuild test` and keep it green.

## Verification / exit criteria

1. Clean build, zero new warnings in our code.
2. `xcodebuild test` still green (7/7).
3. User flips verbosity at runtime and sees it take effect immediately.
4. Log lines show `HH:MM:SS.mmm`, a date header, and the correct category.
5. Console.app shows the subsystem.
6. A release-configuration build defaults to `info`; Debug defaults to `debug`.
7. Sleep/wake lines and a reference-capture line are visibly produced — for the
   reference-capture check, latching with the glasses face-down on a table
   should log the gate/timeout outcome and the quaternion.

## Wear-test (keep it short — that is the point of this slice)

Wearing the glasses: confirm the app behaves exactly as before (attach,
monitors, recenter, distance, zoom), then flip the verbosity toggle and confirm
the log volume changes live. Then, at the desk: sleep the Mac briefly, wake it,
and confirm the sleep/wake lines appear with sensible timestamps. Capture
verbatim user feedback.

## Wrap-up

Write `BETA50A_NOTES.md` covering: which logging implementation you chose and
why; the **category / level scheme** (5.1's pitch-bug hunt and both wake-path
bugs depend on this being documented); the log-path constant's location; what
Task W emits and where; exit-criteria results; and anything that should feed
back into the still-deferred Beta 5.0 tasks (especially rename fallout you
notice — FIX-2 found the test target had been silently broken by the earlier
Panorama rename, so treat similar breakage as likely).

Then **ask the user** before committing, suggest a message, and merge only on
approval. Never commit autonomously. If the wear-test fails, leave the tree
dirty, write up what you learned, and report back.
