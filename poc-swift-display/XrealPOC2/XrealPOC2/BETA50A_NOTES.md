# Beta 5.0a — Logging overhaul (sliced out of Beta 5.0 Foundation)

**Date:** 2026-07-25 · Base: `main` @ `704bebf` (FIX-2 merged, clean tree) ·
Branch: `beta-5.0a-logging` · Model: Opus

Scope pulled forward from Beta 5.0 Foundation per the 2026-07-25 order
("bugs → logging → features"): **Task B** (logging overhaul), **Task C**
(dev/prod defaults, build-split half only), and **Task W** (wake-path
instrumentation). Everything else in Beta 5.0 stays deferred. No renames.

---

## 1. Implementation chosen: `os.Logger` + a custom async file sink

`Log.swift` (new file) is the single wrapper. **Not swift-log**, because:

- **Zero new dependencies** — swift-log would add an SPM package to vendor,
  sign, and bundle into the DMG; `os.Logger` is in the SDK.
- **Console.app for free** — every line goes to unified logging under the app's
  bundle subsystem (`com.benaventi.Panorama`) with a per-category `category`, so
  Console.app / `log show` filter by subsystem + category with no extra work.
- **We keep control of the file-sink threading** — the FIX-1 postmortem's
  load-bearing rule is *never block a thread on a log write*. The file sink is a
  serial `DispatchQueue` (`panorama.log.file`, `.utility`); `emit` stamps the
  wall-clock timestamp on the **caller** thread (cheap, non-blocking, keeps
  ordering truthful even if the queue backs up) and dispatches only the write.
- **Crash durability is covered by unified logging** — the OS persists os_log
  independently, so the async file sink can lose at most the last in-flight lines
  on a hard crash without losing the evidence. (The old logger wrote the file
  synchronously for exactly this reason; unified logging now provides it, so the
  Beta 5.0a prompt's "async file sink" instruction is safe.)

### File format (verified in `/tmp/XrealPOC2.log` from the test run)

```
===== Panorama log — 2026-07-25  (initial level: Debug (verbose)) =====
18:04:02.025  INFO   system  applicationDidFinishLaunching
18:04:02.038  INFO   system/power  sleep/wake instrumentation registered
18:04:02.043  INFO   topology/guardian  [inventory:launch] id=3 uuid=… active=1
18:04:02.043  DEBUG  capture/pace  main display id=5 refresh=60.0 — OK
18:04:02.058  INFO   attach  tryInit: dispatching XrealIMU() … (attempt #1)
```

- **Full date** in the header (the single most important requirement — both
  open bugs are "broke after idle overnight," so the date lets a failure line up
  with a sleep/wake event).
- **`HH:MM:SS.mmm` wall-clock on every line.** Built DateFormatter-free via
  `localtime_r` (thread-safe) so it's cheap on the per-frame debug path.
- Columns: `time  LEVEL  category[/tag]  message`. The elapsed `t=…s` offset the
  old prefixes carried is dropped in favour of wall-clock; the IMU heartbeat
  still prints its own `t=…s` inside the message.
- Console.app shows the same line as `[category] [tag] message` under the
  Panorama subsystem.

---

## 2. Category / level scheme  ← 5.1's pitch-bug hunt + both wake bugs depend on this

Seven **categories** (`LogCategory`), one per subsystem. The six required
(topology/mirror/capture/attach/tracking/config) plus **`system`** for app
lifecycle (launch, sleep/wake) which didn't fit the others.

Four **levels** (`LogLevel`): `debug < info < warn < error`. A line is emitted
to **both** sinks iff `level >= Log.minLevel`.

### Migration table — every legacy call site maps 1:1 (no line deleted)

Grep-ability is preserved: the six category names replace the old `POC4x`
prefixes, and any finer legacy tag survives as the `/tag` suffix.

| Legacy call                    | New call                                   | Level | Category / tag        |
| ------------------------------ | ------------------------------------------ | ----- | --------------------- |
| `pocLog` (AppDelegate, POC4F)  | `Log.info(.attach, …)`                     | info  | attach                |
| `pocLog` (XrealIMU)            | `Log.debug(.tracking, tag:"imu", …)`       | debug | tracking/imu          |
| `poc4hLog("reconfig", …)`      | `Log.info(.topology, tag:"reconfig", …)`   | info  | topology/reconfig     |
| `fix1Log` (guardian/inventory) | `Log.info(.topology, tag:"guardian", …)`   | info  | topology/guardian     |
| `av6Log("timing", …)`          | `Log.debug(.capture, tag:"timing", …)`     | debug | capture/timing        |
| `poc4iLog("topology", …)`      | `Log.info(.topology, …)`                   | info  | topology              |
| `poc4iLog("mirror", …)`        | `Log.info(.mirror, …)`                     | info  | mirror                |
| `poc4iLog("capture", …)`       | `Log.info(.capture, …)`                    | info  | capture               |
| `poc4iLog("attach", …)`        | `Log.info(.attach, …)`                     | info  | attach                |
| `poc4iLog("teardown", …)`      | `Log.info(.attach, tag:"teardown", …)`     | info  | attach/teardown       |
| `poc4iLog("pace", …)`          | `Log.debug(.capture, tag:"pace", …)`       | debug | capture/pace          |
| `poc4jLog("config", …)`        | `Log.info(.config, …)`                     | info  | config                |
| `poc4jLog("tap", …)`           | `Log.info(.config, tag:"tap", …)`          | info  | config/tap            |
| `poc4jLog("hotkey", …)`        | `Log.info(.config, tag:"hotkey", …)`       | info  | config/hotkey         |
| `poc4jLog("confine", …)`       | `Log.info(.config, tag:"confine", …)`      | info  | config/confine        |
| `poc4jLog("zoom", …)`          | `Log.info(.tracking, tag:"zoom", …)`       | info  | tracking/zoom         |
| `poc4jLog("recenter", …)`      | `Log.info(.tracking, tag:"recenter", …)`   | info  | tracking/recenter     |
| `poc4jLog("move", …)`          | `Log.debug(.tracking, tag:"move", …)`      | debug | tracking/move         |
| `poc4jLog("occlusion", …)`     | `Log.debug(.tracking, tag:"occlusion", …)` | debug | tracking/occlusion    |
| `pocPrint` `[draw]`            | `Log.debug(.tracking, tag:"draw", …)`      | debug | tracking/draw         |
| `pocPrint` `[stability]`       | `Log.debug(.tracking, tag:"stability", …)` | debug | tracking/stability    |
| `pocPrint` pollIMU             | `Log.debug(.tracking, tag:"imu", …)`       | debug | tracking/imu          |
| `pocPrint` `[capture:…]`       | `Log.debug(.capture, tag:"frame", …)`      | debug | capture/frame         |
| `pocPrint` SCStream stop error | `Log.warn(.capture, …)`                    | warn  | capture               |

**Level rationale:** chatty / per-frame → `debug` (draw, stability, IMU poll,
capture frame heartbeat, pace, timing, move). Milestone/state → `info`. The
lone genuine error path (SCStream stop failure) → `warn`. Nothing is `error`
yet — a deliberate choice so "Errors only" is quiet until a real fault path is
promoted. **The FIX-2 `[occlusion]` diagnostic survives** as `tracking/occlusion`
at **debug** (the word "occlusion" stays in the category so the FIX-2 wear-test's
`grep occlusion` still works).

**Note for 5.1's pitch-bug hunt:** the reference-capture, IMU, draw and
stability lines are all under **`tracking`** — filter `grep '  tracking'`
(or `grep tracking/` for the tagged subset).

---

## 3. Log-path constant — one place

`Log.filePath` in `Log.swift` (`static let filePath = "/tmp/XrealPOC2.log"`).
Every other reference now reads it: the file sink, the About-tab "Reveal in
Finder" (`revealLogFile`), and the settings snapshot (`logPath`). **The Beta 5.0
rename to `/tmp/Panorama.log` is now a one-line change here** — grep `Log.filePath`.

---

## 4. Task C — dev/prod defaults

`LogLevel.buildDefault` = `#if DEBUG` → `.debug`, else `.info`. Verified:
`SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)"` is defined **only**
in the Debug build config (pbxproj line 373, inside `name = Debug`); Release does
not define `DEBUG`. The Debug test run's header confirms `initial level: Debug`.
The persisted runtime choice (below) overrides the build default when present.

---

## 5. Runtime verbosity toggle (persisted, immediate)

- **Persistence:** `UserDefaults` key `panorama.logVerbosityLevel`. Restored at
  launch by `Log.bootstrap()` (first line of `applicationDidFinishLaunching`),
  falling back to `buildDefault` on first run.
- **Thread-safe level:** `OSAllocatedUnfairLock<LogLevel>` (macOS 13+; target is
  26). Setting `Log.minLevel` persists + logs an audit line and takes effect
  immediately for both sinks.
- **AppDelegate bridge:** `var logLevel: LogLevel` (get/set → `Log.minLevel`,
  then `refreshMenuState()`).
- **Menu bar:** a **Log Level** submenu (4 checkmarked items) rebuilt on every
  open, so the checkmark always reflects the live level.
- **Settings ▸ About ▸ Diagnostics:** a **Log Level** `Picker`, plus a caption
  and the reveal-in-Finder button. Wired through
  `SettingsModel.setLogLevel` / `SettingsSnapshot.logLevel`.

---

## 6. Task W — wake-path instrumentation (instrument only, no fix)

1. **Sleep/wake** (`AppDelegate.registerPowerNotifications`, called from
   `applicationDidFinishLaunching`): observers for
   `NSWorkspace.willSleep / didWake / screensDidSleep / screensDidWake`, each
   logging at **info** under `system/power` with the app-state snapshot
   (glassesPresent / architectureUp / mirrorConfigured / imuInit / sbsEngaged)
   and — crucially — a wall-clock timestamp, so a failure can be lined up with a
   real overnight sleep. A `sleep/wake instrumentation registered` line confirms
   setup (seen in the test-run log).
2. **Reference-orientation capture** (`Renderer.swift`, in the stability-gate
   block): when `referenceQuaternion` is latched, logs at **info** under
   `tracking/reference` — the quaternion `[r,x,y,z]`, `FIRST capture` vs
   `recenter`, elapsed seconds, and **which path fired: `stability gate` or
   `recenterTimeout(2.5s escape)`**. Covers BOTH the initial calibration capture
   (which had *no* log before) and user recenters. This is the line that will
   confirm or kill the **07-25 hypothesis** — glasses resting motionless
   face-down on a table pass the stability gate instantly and latch a face-down
   pose as the head reference. (The pre-existing `tracking/recenter` "captured …
   selected monitor centred" line is retained alongside it.)

Neither wake-path bug is fixed this session — instrumentation only, by design.

---

## 7. Exit criteria

| # | Criterion | Result |
|---|-----------|--------|
| 1 | Clean Debug build, zero new warnings in our code | ✅ BUILD SUCCEEDED, no Swift warnings (4 residual warnings are the pre-existing `ar-drivers` Rust crate) |
| 2 | `xcodebuild test` still green | ✅ **7 tests / 2 suites passed** (Swift Testing runner; the legacy "Executed 0 tests" line is the XCTest bridge summary, not the real result) |
| 3 | User flips verbosity at runtime, immediate effect | ✅ **wear-test 2026-08-08** — flipped Debug→Info from **menu bar** (`13:11:11.713 config/log verbosity set to Info`): last `tracking/draw` DEBUG line was `13:11:11.541`, none after. Flipped back to Debug from **Settings ▸ About** (`13:13:26.683`): per-frame DEBUG lines resumed `13:13:34`. Choice persisted across relaunch (header + menu checkmark + Settings picker all showed Debug). |
| 4 | Lines show `HH:MM:SS.mmm`, date header, correct category | ✅ verified in `/tmp/XrealPOC2.log` |
| 5 | Console.app shows the subsystem | ✅ os_log lines show `[category] [tag]` under `com.benaventi.Panorama` |
| 6 | Release defaults to `info`; Debug defaults to `debug` | ✅ verified statically (DEBUG only in Debug config) + Debug header shows `Debug`; **Release-arm64 build clean** (see §8 for the universal-link caveat) |
| 7 | Sleep/wake + reference-capture lines produced | ✅ **wear-test 2026-08-08** — (7a) all 4 `system/power` lines captured on a real sleep/wake (`13:19:47` will-sleep / screens-did-sleep → `13:19:55` screens-did-wake / system-did-wake) with wall-clock + full app-state snapshot. (7b) `tracking/reference` fired on both a face-down launch (`stability gate`) and a worn launch/recenter — see §10 + §8. |

---

## 8. Feedback into the still-deferred Beta 5.0 tasks (rename fallout etc.)

- **Release universal build is broken by the vendored Rust dylib arch.** A full
  `Release` build fails to link: `libxreal_imu.dylib` in
  `poc-rust-drivers/target/release/` is **arm64-only**, but Release builds
  universal (x86_64 + arm64) → `Undefined symbols for architecture x86_64`. Debug
  builds fine because it uses `ONLY_ACTIVE_ARCH = YES` (arm64). **This is
  pre-existing and unrelated to logging** (a Release-arm64-only build succeeds).
  It will bite the Beta 5.0 DMG rebuild — the Rust dylib must be built universal
  (or the app pinned to arm64) before a Release/DMG build works. Not fixed here.
- **Product is already `Panorama`; project/target/scheme are still `XrealPOC2`.**
  Confirmed: `PRODUCT_NAME`/module = `Panorama`, bundle id `com.benaventi.Panorama`,
  but the `.xcodeproj`, scheme, target and folder are still `XrealPOC2`. This is
  the split FIX-2 warned about (it re-broke the test target). I kept the split as
  instructed (no renames). The unified-logging subsystem uses the runtime bundle
  id, so it will follow the eventual rename automatically.
- **Log tag scheme is now documented (this file, §2)** — Beta 5.0 Task A's
  "unify POC tags under subsystem categories" is effectively done; the remaining
  rename work there is cosmetic (project/target/scheme/folder + `/tmp/Panorama.log`
  via `Log.filePath`).
- **NEW (2026-08-08 wear-test) — face-down reference-capture bug, now with
  before/after logs. NEXT BRANCH.** Launching with the glasses motionless
  face-down on a table latches a ~90° face-down pose as the head reference
  (`FIRST capture … [r +0.07, x -0.71, …]`), which breaks **pitch** tracking
  (monitors follow up/down; yaw fine) for the whole session — a subsequent worn
  recenter did **not** clear it. Launching **worn** captures an upright reference
  (`[r +0.99, …]`) and pitch is correct + unreproducible. This is the Task-W
  instrumentation doing its job: the `tracking/reference` line is exactly the
  evidence. **Fix belongs on a dedicated branch off `main`** (it's a tracking
  behaviour change, not logging); saved evidence:
  `/tmp/XrealPOC2.beta50a-run{1,2,3}.log`. Likely directions to investigate:
  reject/re-arm the reference when the initial pose is far from upright, or don't
  latch a FIRST capture until the HMD is actually being worn. Details + verbatim
  quotes in §10.
- **Residual bare `print()` calls remain out of scope but noted.** ~33 bare
  `print()` in `Renderer.swift` (and a few elsewhere) are stdout-only and were
  NOT part of the poc*Log family, so they were left as-is to keep this slice
  tight. They are a *latent* FIX-1-style risk (a bare `print` on the render
  thread can block if Xcode's stdout pipe stalls). Recommend folding them into
  `Log.debug(.tracking, …)` in a later pass — cheap, removes the last block risk,
  and completes the "Spring Boot" migration.

---

## 9. Files touched

- **New:** `Log.swift` (the wrapper), `BETA50A_NOTES.md` (this file).
- **Migrated call sites / edits:** `AppDelegate.swift` (removed the legacy logger
  block; `Log.bootstrap()`; `registerPowerNotifications()`; `logLevel` bridge;
  snapshot `logLevel`; path constant), `Renderer.swift` (draw/stability
  heartbeats; Task W reference-capture line), `ScreenCapture.swift`,
  `ArrangementStore.swift`, `LayoutStore.swift`, `EventTapController.swift`,
  `GameViewController.swift`, `XrealIMU.swift` (all call-site migrations),
  `MenuBarController.swift` (Log Level submenu + action), `SettingsModel.swift`
  + `SettingsView.swift` (About-tab picker).

---

## 10. Wear-test (to be filled in) + commit

Wear-test plan (kept short — the point of this slice):
1. Wearing the glasses: attach, monitors, recenter, distance, zoom behave
   exactly as before.
2. Flip the verbosity toggle (menu **and** Settings) and confirm the log volume
   changes **live** (debug shows per-frame `tracking/draw` etc.; info hides them).
3. At the desk: sleep the Mac briefly, wake it, confirm `system/power` lines
   appear with sensible wall-clock timestamps.
4. With the glasses resting **face-down on a table**, launch and confirm a
   `tracking/reference` line logs the gate/timeout outcome and the quaternion
   (the 07-25 hypothesis check).

### Results — wear-test 2026-08-08 (Debug build, 3 monitors)

Preserved logs (each launch truncates `/tmp/XrealPOC2.log`):
`/tmp/XrealPOC2.beta50a-run1.log` (face-down launch), `…-run2.log` (worn
launch + verbosity flips), `…-run3.log` (persistence relaunch + sleep/wake).

**1. Nothing regressed.** PASS.
- Distance in/out + gaze zoom: user — *"yes those ones works"*.
- Occlusion (FIX-2): user — *"when I move the mainone closer it is on front of
  the other one"* (nearer paints on top). ✅
- Head tracking: correct on a **worn** launch (see finding below).

**2. Runtime verbosity (crit 3).** PASS. Menu + Settings both flip live; see §7
row 3 for the log evidence. User on the transition boundary in the file:
*"I chnated it to info then look at the logger file it says info then I changed
it to debugger … and now I see some lines info some lines dbug"* (expected — the
file accumulates the info-only stretch then debug resumes). Persistence: user
confirmed *"both are in debug"* (menu checkmark + Settings picker) after relaunch.

**3. Sleep/wake (crit 7a).** PASS. All 4 `system/power` lines captured (see §7
row 7). Wake-recovery of the AR display was not judged here (separate issue).

**4. Face-down reference capture (crit 7b) — the 07-25 hypothesis check.** PASS
(line produced) and it surfaced a **real, reproducible tracking bug** (see §8).
- **Run 1 — glasses resting face-down on the table at launch:** FIRST capture
  latched `via stability gate` after **5.9 s** —
  `referenceQuaternion=[r +0.0660, x -0.7105, y -0.0658, z -0.6975]` (r≈0.07, a
  ~90° tilt — a face-down pose). User then wore them and reported:
  *"when I look down or look up the monitors foolws me, when I trjun to the
  right or the left it works"* — i.e. **pitch is broken, yaw is fine**. A worn
  recenter did **not** clear it: *"It didnt fixed it. I think it actually
  cuased it"* (that recenter latched
  `[r +0.2800, x +0.1281, y +0.0345, z -0.9508]`).
- **Run 2 — glasses worn at launch:** FIRST capture
  `[r +0.9908, x -0.0027, y +0.1352, z +0.0017]` (r≈0.99, upright). Pitch
  correct: *"I pitch up/down turneed right/left, everything worked."* User then
  hammered recenter (long holds, no-settle, looking down/front, moving during
  capture): *"So I wasnt able to reproduce the issue"*.
- **What the two log lines actually show:** a motionless face-down HMD **does**
  latch a face-down pose as the head reference, and that reference produces the
  pitch-follow. **Nuance recorded faithfully:** it latched via the *stability
  gate* after ~5.9 s — **not** "instantly" and **not** via the 2.5 s timeout, so
  the 07-25 wording ("pass the gate instantly") is not literally what we saw.
  The correlation (face-down first-capture ⇒ broken pitch; worn first-capture ⇒
  correct) is strong. Not fixed this session by design.

**Commit:** awaiting explicit user approval (user chose: commit the logging
slice clean first, then fix the reference bug on a fresh branch off `main`).
