# POC 4F-Rust — display-mode setter exposed through the FFI

Reactivated POC 2.5: expose `ar-drivers`'s display-mode setter through
the dylib's C API so the Swift app can engage SBS 3D programmatically
at launch (the Rust half of the auto-setup work).

## ar-drivers API used

- `ar_drivers::DisplayMode` enum (variants `SameOnBoth`, `Stereo`,
  `HalfSBS`, `HighRefreshRate`, `HighRefreshRateSBS`) —
  [vendor/ar-drivers/src/lib.rs:154-169](vendor/ar-drivers/src/lib.rs#L154-L169).
- `ARGlasses::set_display_mode(&mut self, DisplayMode) -> Result<()>` —
  [vendor/ar-drivers/src/lib.rs:189](vendor/ar-drivers/src/lib.rs#L189).
- NrealAir impl (the variant we care about for Air 2 Pro): MCU command
  `0x08` with one data byte — `1 → SameOnBoth (2D, 1920×1080)`,
  `3 → Stereo (SBS, 3840×1080)` —
  [vendor/ar-drivers/src/nreal_air.rs:84-102](vendor/ar-drivers/src/nreal_air.rs#L84-L102).

Mapping chosen for the FFI int parameter:

| `mode` arg | DisplayMode variant | What the glasses do                |
|------------|---------------------|------------------------------------|
| `0`        | `SameOnBoth`        | 2D, 1920×1080                      |
| `1`        | `Stereo`            | SBS 3D, 3840×1080                  |
| other      | (rejected, rc = -3) | —                                  |

We don't surface `HalfSBS` / `HighRefreshRate` / `HighRefreshRateSBS`
because the auto-setup flow only needs the two modes the Swift app
will toggle between.

## Structural change — why a command channel

`Runner::start` moves the `Box<dyn ARGlasses>` into the IMU thread,
which then calls `glasses.read_event()` in a tight loop (blocks up to
`IMU_TIMEOUT = 250 ms` per call). `set_display_mode` runs against the
same MCU control channel that `read_event` polls for MCU packets —
sharing the handle behind a `Mutex` would deadlock against the
blocking read.

So `Runner` now owns a `Sender<Command>` and the IMU thread owns the
matching `Receiver<Command>`. Between each `read_event` iteration the
thread drains the channel via `try_recv()` and executes pending
commands directly on `glasses` (which it already owns mutably). The
FFI call sends `Command::SetDisplayMode { mode, reply }` and blocks
on `reply.recv()` — worst-case latency = one `read_event` block
≈ 250 ms.

This pattern generalises to any future MCU-side control we want to
surface (brightness, IPD, etc.) — just add another `Command` variant
and a `Runner` method.

## Diff — [src/lib.rs](src/lib.rs)

```diff
 use std::os::raw::c_int;
 use std::panic::{AssertUnwindSafe, catch_unwind};
 use std::sync::Mutex;

+use ar_drivers::DisplayMode;
+
 use crate::fusion::MagMode;
 use crate::runner::{Runner, RunnerError};
```

```diff
+/// Set the glasses' display mode over the MCU control channel.
+///
+/// `mode`:
+///    0 → 2D    (1920x1080, DisplayMode::SameOnBoth)
+///    1 → SBS 3D (3840x1080, DisplayMode::Stereo)
+///
+/// Returns:
+///   0  on success.
+///  -1  if not initialized.
+///  -3  for any other error (unknown mode, hardware error, or panic).
+#[unsafe(no_mangle)]
+pub extern "C" fn xreal_set_display_mode(mode: c_int) -> c_int {
+    catch_unwind(AssertUnwindSafe(|| {
+        let display_mode = match mode {
+            0 => DisplayMode::SameOnBoth,
+            1 => DisplayMode::Stereo,
+            _ => return -3,
+        };
+        let guard = lock_runner();
+        let runner = match guard.as_ref() {
+            Some(r) => r,
+            None => return -1,
+        };
+        match runner.set_display_mode(display_mode) {
+            Ok(()) => 0,
+            Err(msg) => {
+                eprintln!("[xreal-imu] set_display_mode failed: {msg}");
+                -3
+            }
+        }
+    }))
+    .unwrap_or(-3)
+}
+
 /// Stop the thread, close glasses. Idempotent.
```

## Diff — [src/runner.rs](src/runner.rs)

```diff
-use ar_drivers::{ARGlasses, Error as ArError, GlassesEvent, any_glasses};
+use ar_drivers::{ARGlasses, DisplayMode, Error as ArError, GlassesEvent, any_glasses};
 use nalgebra::{UnitQuaternion, Vector3};
 use std::sync::atomic::{AtomicBool, Ordering};
+use std::sync::mpsc::{self, Receiver, Sender};
 use std::sync::{Arc, Mutex};
 use std::thread::{self, JoinHandle};

 use crate::fusion::{FusionPipeline, MagMode};
+
+enum Command {
+    SetDisplayMode {
+        mode: DisplayMode,
+        reply: Sender<Result<(), String>>,
+    },
+}
```

```diff
 pub struct Runner {
     stop: Arc<AtomicBool>,
     snapshot: Arc<Mutex<Snapshot>>,
     handle: Option<JoinHandle<()>>,
+    command_tx: Sender<Command>,
 }
```

```diff
     pub fn start(mag_mode: MagMode) -> Result<Self, RunnerError> {
         let glasses = any_glasses()?;
         let stop = Arc::new(AtomicBool::new(false));
         let snapshot = Arc::new(Mutex::new(Snapshot::default()));
+        let (command_tx, command_rx) = mpsc::channel::<Command>();

         let thread_stop = Arc::clone(&stop);
         let thread_snapshot = Arc::clone(&snapshot);
         let handle = thread::Builder::new()
             .name("xreal-imu".into())
-            .spawn(move || run_loop(glasses, mag_mode, thread_stop, thread_snapshot))
+            .spawn(move || run_loop(glasses, mag_mode, thread_stop, thread_snapshot, command_rx))
             .map_err(|e| RunnerError::Other(format!("spawn imu thread: {e}")))?;

         Ok(Self {
             stop,
             snapshot,
             handle: Some(handle),
+            command_tx,
         })
     }
+
+    pub fn set_display_mode(&self, mode: DisplayMode) -> Result<(), String> {
+        let (reply_tx, reply_rx) = mpsc::channel();
+        self.command_tx
+            .send(Command::SetDisplayMode { mode, reply: reply_tx })
+            .map_err(|e| format!("imu thread gone: {e}"))?;
+        reply_rx.recv().map_err(|e| format!("no reply from imu thread: {e}"))?
+    }
```

```diff
 fn run_loop(
     mut glasses: Box<dyn ARGlasses>,
     mag_mode: MagMode,
     stop: Arc<AtomicBool>,
     snapshot: Arc<Mutex<Snapshot>>,
+    command_rx: Receiver<Command>,
 ) {
     let mut pipeline = FusionPipeline::new(mag_mode);
     let mut last_raw_mag: Option<[f32; 3]> = None;

     while !stop.load(Ordering::Acquire) {
+        while let Ok(cmd) = command_rx.try_recv() {
+            match cmd {
+                Command::SetDisplayMode { mode, reply } => {
+                    let result = glasses.set_display_mode(mode).map_err(|e| e.to_string());
+                    let _ = reply.send(result);
+                }
+            }
+        }
         match glasses.read_event() {
```

## Diff — [include/xreal_imu.h](include/xreal_imu.h)

```diff
+/* Set the glasses' display mode over the MCU control channel.
+ *   mode = 0 → 2D    (1920x1080)
+ *   mode = 1 → SBS 3D (3840x1080)
+ * Returns 0 on success, -1 if not initialised, -3 on unknown mode,
+ * hardware error, or panic. The call blocks until the IMU thread has
+ * issued the command (worst case ~250 ms, the IMU read timeout). */
+int xreal_set_display_mode(int mode);
+
 /* Stop the IMU thread and close the glasses. Idempotent; always returns
  * 0 except on internal panic (-3). */
 int xreal_shutdown(void);
```

## Exported symbols (dylib, post-build)

```
$ nm -gU target/release/libxreal_imu.dylib | grep xreal_
000000000000a3a4 T _xreal_get_angular_velocity
000000000000a55c T _xreal_get_orientation
000000000000a710 T _xreal_init
000000000000a998 T _xreal_set_display_mode
000000000000abc0 T _xreal_shutdown
```

Four existing entry points unchanged, one new entry point added —
matches the constraints.

## display-mode-test output (verbatim)

```
display-mode-test: xreal_init()
  -> rc = 0
display-mode-test: xreal_set_display_mode(1) [SBS 3D]
  -> rc = 0
set to SBS — check System Settings > Displays: glasses should now show 3840x1080
display-mode-test: xreal_set_display_mode(0) [2D]
  -> rc = 0
set to 2D — glasses should be back to 1920x1080
display-mode-test: xreal_shutdown()
  -> rc = 0
display-mode-test: done
```

All three FFI calls returned `0`. Total wall-clock ≈ 6.5 s (matches
the expected 500 ms + 3 s + 3 s + shutdown).

## Did System Settings > Displays show the resolution flip on cue?

**YES — confirmed visually on the second run.**

First run used 3 s holds per state, which wasn't long enough for the
user to look at System Settings between flips (and the macOS
mirror/extend sheet, see "Surprises" below, ate part of the window).
Bumped the holds to 12 s each and re-ran. User confirmed the
glasses went `1920×1080 → 3840×1080 → 1920×1080` on cue, matching
the `rc = 0` from each FFI call.

## Surprises

1. **macOS pops the "Mirror or Extend" arrangement sheet on every
   mode change.** Every time the glasses' EDID changes (which is
   what a 2D↔SBS toggle is, from the OS's perspective), macOS
   treats it as a fresh display attach and prompts for arrangement.
   This is not a Rust-FFI bug — there's nothing the dylib can do
   to suppress it; it's a `CGDirectDisplay` / window-server layer
   concern. Handing this cleanly belongs to POC 4F-Swift, which
   needs to either pre-configure Extended persistently, only toggle
   once at app launch, or drive `CGDisplayConfigureWithOptions`
   ahead of the sheet. (Saved as a project memory:
   `project-macos-display-mode-reconnect.md`.)

2. **3 s holds were too short for human verification.** The first
   smoke run only held each state for 3 s; with the macOS sheet
   appearing immediately, the user didn't have time to look at the
   resolution in System Settings before the next flip. 12 s holds
   were comfortable. Worth keeping in mind for future hands-on
   verification binaries — give the human enough time to look,
   not just enough time for the command to land.

Two minor design notes (not surprises, just observations):

- The 250 ms worst-case latency on `xreal_set_display_mode` could
  matter if a future caller wants to issue commands at high
  frequency, but for the intended use case (one toggle at app
  launch) it's invisible.
- The Runner now has a generic command-channel mechanism. Future
  POCs that need to surface other MCU operations (brightness,
  IPD, etc.) should add `Command` variants here rather than try
  to share the glasses handle.
- The pre-existing `xreal-set-mode` binary still works and remains
  unchanged — it talks directly to `ar-drivers::any_glasses` and
  does not go through the dylib at all. The two paths coexist
  cleanly.
