# Code Audit — 2026-07-01

Full review of both sides of the codebase by two independent audit agents (Rust
driver + Swift app), cross-checked against the handoff docs and POC notes.
Findings verified against actual code with file:line references.

---

## ⚠️ First: docs are behind the code

`PROJECT_SUMMARY_2026-06-13.md` says POC 4H "has not been executed yet" — but
`AppDelegate.swift` **already contains the full 4H flow**
(`CGDisplayCaptureWithOptions`, shielding-level `KeyableBorderlessWindow`,
timing collector, reconfiguration handler). An implementation session ran
between 06-13 and now without the summary being updated.

**Action:** confirm 4H wear-test results, look for a `POC4H_NOTES.md`, and
update the summary/handoff docs before starting POC 4I.

Also verified good news: the POC 4G cleanup was fully executed — no
BetterDisplay leftovers, no `VirtualDisplayManager.swift`, no `Vendor/` debris
anywhere in the Swift tree.

---

## Critical — fix before anything else

### C1. Head tracking silently dead when glasses are already in SBS at launch (Swift)
`AppDelegate.swift:249` wires the IMU into the renderer via
`NSApp.windows.first?.contentViewController as? GameViewController`. But when
the glasses launch already at 3840×1080, `attachToGlasses()` runs first and
re-hosts the `GameViewController` onto `captureWindow`, leaving the storyboard
window empty. The background IMU init then finds no renderer → `renderer.imu`
is never set → scene stays head-locked while `pollIMU` happily prints
quaternions. Note `teardownIMU()` (line 336) already does the correct dual
lookup; the wiring path doesn't.
**Fix:** hold an explicit `gameViewController` property set once at launch (or
a `currentGameViewController` helper checking `captureWindow` first, mirroring
line 336) and use it at lines 155/249.

### C2. Any IMU read error permanently kills tracking — including a 250 ms timeout (Rust)
`runner.rs:176-179` exits the reader thread on **any** `read_event` error. The
vendored driver returns `PacketTimeout` after 250 ms of silence — which happens
when the glasses are folded (documented!) or on a transient USB stall, not just
unplug. After that the FFI keeps returning `0` with a frozen quaternion
forever; Swift cannot tell "alive" from "died 10 minutes ago."
**Fix:** `continue` on `PacketTimeout` (with a consecutive-timeout cap), treat
only real disconnects as fatal, and record thread liveness in the shared state.

### C3. `fatalError` on unexpected FFI codes in the 60 Hz render path (Swift)
`XrealIMU.swift:36,60` — `latestQuaternion()` is called every frame; only `-4`
is tolerated, anything else crashes the app mid-session with the display still
captured. On unplug, the Rust thread dies before Swift teardown runs — a
window of many frames. A yanked peripheral should never be a crash.
**Fix:** return `nil` + log for all non-zero codes; optionally notify
AppDelegate to tear down proactively.

---

## High priority

### H1. No staleness/health signal in the FFI (Rust) — pairs with C2/C3
`lib.rs:74-97` — getter returns `-4` only before the first-ever sample; after
that it can never report a problem. Swift needs sample age to detect stalls
and do correct prediction.
**Fix:** store sample timestamp in `Snapshot`; add `xreal_get_status()` or an
extended getter returning sample age; new code (`-5`) when the thread exited.
Consider an auto-reconnect loop in `run_loop` (retry `any_glasses()` with
backoff) to make unplug/replug survivable with zero Swift changes.

### H2. IOSurface can be recycled while GPU still samples it (Swift)
`ScreenCapture.swift:158-161` drops the previous `CVMetalTexture` when a new
frame arrives, returning its IOSurface to SCStream's pool while the render
commit may still be in flight → tearing/corruption under load.
**Fix:** release the wrapper pair in `cmdBuf.addCompletedHandler`, or keep a
small ring sized to max frames-in-flight.

### H3. Reconfig handler acts on `.beginConfigurationFlag` events (Swift)
`AppDelegate.swift:548-578` — the callback fires before *and* after a display
change; during a benign mode change (the SBS EDID switch itself) the display
can transiently read inactive, triggering a spurious full teardown.
**Fix:** early-return on `beginConfigurationFlag`; debounce disconnect
decisions ~200–500 ms.

### H4. Retina capture at half resolution — points vs pixels (Swift)
`ScreenCapture.swift:101-102` sets `config.width/height` from `SCDisplay`
**points**; on Retina the captured texture is 1× → soft text on the floating
monitor, which is the whole product.
**Fix:** multiply by scale factor (`SCContentFilter.pointPixelScale` or
`NSScreen.backingScaleFactor`).

### H5. `xreal_set_display_mode` can block orientation reads for seconds (Rust)
`lib.rs:150-161` holds the global `RUNNER` mutex while waiting on the MCU
reply; the vendored command path can take up to 64×1000 ms worst case, far
beyond the header's promised ~250 ms — freezing render-thread orientation
polling meanwhile.
**Fix:** drop the guard before the blocking `recv()` (clone `command_tx` out),
or use `recv_timeout(2s)` → `-3`.

### H6. SCStream death is terminal and silent (Swift)
`ScreenCapture.swift:174-176` — `didStopWithError` only prints. Sleep/wake,
TCC revocation, or topology changes leave a stale frame forever.
**Fix:** nil out textures on stop, restart with backoff, listen for
`NSWorkspace.didWakeNotification`.

---

## Medium

- **M1. Unclamped dt in fusion** (`fusion.rs:130-133`): forward timestamp jumps
  (packet-loss burst, re-wake) cause one giant integration step → orientation
  snap. Clamp `dt` to e.g. `1e-4..0.05` and log when it engages.
- **M2. Quaternion + angular velocity read non-atomically** (`lib.rs:74-130`):
  two separate lock acquisitions can pair sample N with sample N+k — matters
  for prediction. Add a combined `xreal_get_pose()` getter.
- **M3. Dylib load-path fragility** (`project.pbxproj:49,272,447,455`):
  absolute `~/...` paths everywhere, and the embedded dylib is
  likely dead weight — cargo doesn't set `LC_ID_DYLIB` to `@rpath/...`, so the
  app probably loads from the build tree (`cargo clean` would break a built
  app). Verify with `otool -D`; add `install_name_tool -id` to the build
  script; make paths `$(SRCROOT)`-relative.
- **M4. Swift-6 time bomb** (`project.pbxproj:463` +
  `ScreenCapture.swift:113,122`): default `@MainActor` isolation with the
  SCStream callback on a background queue = dynamic-isolation crash the moment
  the project moves to Swift 6 mode. Mark `ScreenCapture` `nonisolated`; use a
  dedicated **serial** queue (a global concurrent queue also allows
  out-of-order frame swaps).
- **M5. Capture-target selection could target the owned display**
  (`ScreenCapture.swift:75-77`): fallback `?? content.displays.first` could
  pick the glasses display in single-display/clamshell edge cases → feedback
  loop. Exclude `capturedDisplayID` explicitly; add a `stop()` method (the
  stream output registration also retains `ScreenCapture` — leaks on
  reassignment, relevant for POC 4I display switching).

---

## Minor / cleanup

- `runner.rs:60-63`: stale comment claims mag default is `OnUncalibrated`; it's
  `Off`. A future agent could "fix" the wrong thing.
- `lib.rs:21` + `xreal_imu.h:7`: "four entry points" — there are five since 4F.
- `xreal_imu.h:133-140`: duplicated phrase typo; thread-safety contract is
  more conservative than reality (everything is serialized by one mutex).
- `fusion.rs:174-177`: `OnUncalibrated` branch lacks the zero-mag guard the
  `OnCalibrated` branch has — inconsistent; hoist the check.
- `runner.rs:105,112`: poisoned snapshot mutex reports as "warming up" (`-4`);
  use the same poison-recovery as `lock_runner()`.
- `main.rs:14-15`: doc promises Ctrl+C summary; no handler exists.
- `AppDelegate.swift:342-363`: `pollIMU` prints quaternions at 10 Hz forever —
  drowns the useful `POC4H[...]` logs. Gate behind a debug flag; use
  block-based `[weak self]` timer.
- `AppDelegate.swift:508`: force-unwrap `capturedDisplayID!` — one refactor
  from a crash; use `guard let`.
- `AppDelegate.swift:134`: `hideMenuBar/hideDock` is a 4F-era workaround; under
  4H it only hides the menu bar/Dock on the **laptop** when the app is
  frontmost. Reevaluate.
- Repeated `NSApp.windows.first` window-guessing (lines 142, 155, 249, 524,
  570) — hold explicit references (fixes C1 too).
- `XrealIMU.swift:17-29`: throwing init runs `deinit` → `xreal_shutdown()` on
  every failed retry (up to 10× during plug-in). Use a static factory.
- `ShaderTypes.h`: misnamed (it's the bridging header, no shader types) —
  rename/document so nobody deletes it and breaks FFI.
- Unused `ColorMap.textureset` template asset; `Cargo.toml:9` unused
  `staticlib` crate-type. Delete both.
- `ScreenCapture.swift`: never calls `CVMetalTextureCacheFlush`; do so on
  stream stop.

---

## Improvements (things that work but should be better)

1. **Presentation-time measurement** (`GameViewController.swift:71-84`): the
   Tahoe-bug timing collector measures CPU callback cadence with wall clock,
   not glass presentation. Use `drawable.addPresentedHandler` +
   `presentedTime`, and `CACurrentMediaTime` for intervals — otherwise the
   `POC4H[timing]` data can't actually catch the bug.
2. **Frames-in-flight semaphore** (Renderer.swift:423-459): none today; a 2–3
   deep semaphore pairs with H2's completion handler and gives deterministic
   latency for prediction.
3. **Adaptive prediction horizon** (`Renderer.swift:73`): hardcoded 20 ms
   underpredicts if the Tahoe bug drops frames to ~33 ms → world-lock swims.
   Derive per-frame from measured presentation interval.
4. **Aspect from drawable size** (`Renderer.swift:404`): hardcoded 1920/1080;
   compute from `drawableSize` to avoid distortion when hosted in the small
   storyboard window.
5. **Log callback for the dylib** (`lib.rs`, `runner.rs`): `eprintln!` from a
   dylib in a GUI app goes nowhere. Add `xreal_set_log_callback` or `os_log`.
6. **Fusion tuning as options struct** (`fusion.rs:105-111`): gains/rejection
   thresholds are hardcoded; thread options through `xreal_init` if drift
   tuning continues.

---

## Verified solid (checked, no action needed)

- Rust FFI lifecycle: init/shutdown/double-init correctly guarded; `catch_unwind`
  on every entry point — no unwind crosses FFI; no hot-path unwraps or busy-loops.
- Header return codes match implementation; frame-convention docs match
  `fusion.rs` (NzPxNy swap, WXYZ order).
- Stereo/orientation math: per-eye translations, RH [0,1]-depth projection,
  NED→Metal conjugation, prediction axis swap, yaw extraction — all correct.
- POC 4G cleanup fully executed; no leftovers.

---

## Suggested order of attack

1. **Resolve the docs/code discrepancy** — confirm 4H status, update summary.
2. **C1 + C2 + C3 + H1 together** — they're one theme: "tracking dies silently
   or crashes." One Rust prompt (C2+H1) + one Swift prompt (C1+C3) for the
   Xcode extension.
3. **H2 + improvement 2** (texture lifetime + frames-in-flight) — one renderer pass.
4. **H3 + H6** (reconfig + stream recovery) — one robustness pass.
5. **H4** (Retina) — small, high visible payoff.
6. **M-items and cleanup** — batch into a single housekeeping prompt.
7. **Improvement 1** (presentation timing) — before trusting any Tahoe-bug data.
