# Beta 5.0a — FINISH the logging slice (wear-test + commit)

**Run with: Opus.** **Environment:** Claude Code extension inside Xcode.

**IMPORTANT — the implementation is already done.** A prior session (2026-07-25)
wrote all the code; it has been sitting uncommitted for two weeks. **Do not
re-implement anything, and do not start from the original
`BETA50A_LOGGING_PROMPT.md`.** Your job is only to (1) confirm the tree is
intact, (2) run the short wear-test that was never done, (3) fill in the two
open exit criteria, (4) commit and merge with the user's approval.

---

## Paths

**Swift app:** `<repo-root>/poc-swift-display/XrealPOC2/`

**Read first (your source of truth — it documents what already exists):**
`<repo-root>/poc-swift-display/XrealPOC2/XrealPOC2/BETA50A_NOTES.md`
— especially **§7** (exit criteria; #3 and #7 are the ⏳ ones you must close),
**§10** (the wear-test plan), and **§8** (findings to carry forward).

**Update that same file** with your results — do not create a new notes file.

## Expected starting state (verify before touching anything)

- Branch `beta-5.0a-logging`, based on `main` @ `704bebf`.
- Uncommitted: 11 modified files plus new untracked `XrealPOC2/Log.swift` and
  `XrealPOC2/BETA50A_NOTES.md`.
- If the tree does NOT look like this, **stop and tell the user** rather than
  guessing — two weeks have passed and something may have changed.

Then rebuild and re-confirm the green baseline before wear-testing: clean Debug
build (zero new warnings in our code) and `xcodebuild test` (expect 7/7).

## The wear-test (this is the actual work — drive it interactively)

Per §10 of the notes. Capture **verbatim** user quotes for each step.

1. **Nothing regressed.** Wearing the glasses: attach, monitors, recenter,
   distance (`⌘⌥,` / `⌘⌥.`), and gaze zoom all behave exactly as before. FIX-2's
   occlusion ordering still correct (nearer monitor covers farther).
2. **Exit criterion 3 — runtime verbosity.** Flip the log level from the
   **menu bar** submenu *and* from **Settings ▸ About ▸ Diagnostics**. Confirm
   the change takes effect **live** in `/tmp/XrealPOC2.log`: at `debug` the
   per-frame `tracking/draw` and `tracking/stability` lines appear; at `info`
   they stop. Confirm the checkmark/picker reflects the live level, and that the
   choice survives a relaunch (it's persisted).
3. **Exit criterion 7a — sleep/wake.** At the desk, sleep the Mac briefly, wake
   it, and confirm `system/power` lines appear with sensible wall-clock
   timestamps and the app-state snapshot.
4. **Exit criterion 7b — the reference-capture check (do this carefully).**
   Launch with the glasses **resting face-down on a table**, and confirm the
   `tracking/reference` line reports the quaternion plus **which path fired —
   `stability gate` or `recenterTimeout(2.5s escape)`**. Then repeat while
   actually wearing them, and compare.
   **This is evidence for the open 2026-07-25 hypothesis:** that motionless
   glasses on a table pass the stability gate instantly and latch a face-down
   pose as the head reference. Record what you observe plainly — do **not** try
   to fix it in this session, and do not declare the hypothesis proven or
   disproven beyond what the two log lines actually show.

## Scope discipline

Fix nothing beyond trivial breakage found while wear-testing. In particular, do
**not** touch in this session: the broken Release universal build (arm64-only
Rust dylib), the ~33 remaining bare `print()` calls, any renames, or either
wake-path bug. All four are logged as separate pending items.

## Wrap-up

Update `BETA50A_NOTES.md`: complete the §7 exit-criteria table (3 and 7 → pass
or fail), fill in §10 with results and verbatim quotes, and add anything new to
§8. Then **ask the user** whether to commit and merge, suggesting:

```
Beta 5.0a: logging overhaul — levels/categories, wall-clock timestamps,
runtime verbosity toggle, wake-path instrumentation

- New Log.swift: os.Logger + async file sink (never blocks — FIX-1 lesson)
- 4 levels x 7 categories; 1:1 migration of every legacy poc*Log call site
- HH:MM:SS.mmm on every line + dated header; Log.filePath single path constant
- Debug defaults to debug, Release to info; persisted runtime toggle (menu + Settings)
- Task W: sleep/wake + reference-quaternion capture instrumentation (no fixes)
- See BETA50A_NOTES.md
```

Commit only after explicit approval, then merge to `main`. If the wear-test
fails, leave the tree dirty, write up what happened, and report back instead of
iterating blindly.
