# POC 3A — Rust dylib + C API

## Setup

Before POC 3A this crate was a single binary package: `xreal-imu-poc` (the
POC 1 / POC 1.5 CLI), plus `enumerate` and `xreal-set-mode` helper bins
under `src/bin/`. `src/main.rs` declared `mod fusion;` and drove
`FusionPipeline` directly. Glasses access went through vendored
ar-drivers (PID widening + mag emit). `fusion-ahrs` 0.4.0 + `nalgebra`
0.34 handled the AHRS.

POC 3A is purely additive: a `[lib]` target alongside the binaries, the
read/fuse loop wrapped in a `Runner`, a four-function C API, and an
end-to-end test bin that exercises the API lifecycle. No existing CLI
behaviour was changed.

## Implementation

### Step 1: Cargo.toml lib target

Added a `[lib]` block. `rlib` was included alongside `cdylib` and
`staticlib` so the in-tree `lib-test` bin can pull in the crate via
cargo's normal dependency graph (a plain `cdylib`/`staticlib`-only lib
isn't consumable by sibling Rust binaries in the same package).

Diff (relative to POC 1.5):

```toml
+[lib]
+name = "xreal_imu"
+crate-type = ["cdylib", "staticlib", "rlib"]
+path = "src/lib.rs"
```

No dependency changes.

### Step 2: Runner refactor

New module `src/runner.rs`. Owns the `Box<dyn ARGlasses>`, a
`FusionPipeline`, and the background IMU thread. Shared state is an
`Arc<Mutex<Snapshot>>`; a `Snapshot` is a `Copy` struct holding
`Option<UnitQuaternion<f32>>` plus `Option<Vector3<f32>>`. Thread
shutdown is signalled via `Arc<AtomicBool>` and joined in `stop()`
(also driven from `Drop`).

Decision points:

- **Synchronisation primitive.** `std::sync::Mutex<Snapshot>`. Atomics on
  a 7-float struct would need either a separate atomic per field (with
  consistency hazards) or a seqlock; not worth it for ~µs hold times at
  1 kHz write / 120 Hz read.
- **MagMode default.** `Runner::start(MagMode::OnUncalibrated)` is what
  the library calls. POC 1.5 measurements showed mag-on-uncal is the
  practical sweet spot for at-rest stability (0.29° drift over 5 min),
  needs no rotation warmup, and locks yaw to magnetic heading. Mag-cal
  was deliberately not exposed in this PoC's C API — calibration mode is
  a compile-time / call-site choice inside the Rust library, not part of
  the Swift surface.
- **Angular velocity source.** The runner snapshots the raw gyro from
  each `AccGyro` event (already rad/s out of the ar-drivers parser).
  fusion-ahrs 0.4.0 doesn't expose the bias-corrected gyro publicly, so
  bias-correction is left to a future POC.
- **Shutdown.** No timeout on `read_event()`; with ~1 kHz events the
  blocking call returns at most ~1 ms after the atomic is set, which is
  fine for join latency.
- **CLI not rewired through Runner** (scope deviation, flagged and
  confirmed mid-task). The CLI's interactive warmup/settle/measure UX
  needs per-sample observation of `FusionPipeline` (mag spans, dt,
  sample counts) that the Runner deliberately doesn't expose because
  Swift doesn't need any of it. Both bin and lib still go through the
  same `crate::fusion::FusionPipeline` source — one pipeline, two
  drivers. `src/main.rs` was updated to drop its inline `mod fusion;` in
  favour of `use xreal_imu::fusion::{FusionPipeline, MagMode};` so the
  fusion source is compiled exactly once.

`Runner` API (verbatim):

```rust
impl Runner {
    pub fn start(mag_mode: MagMode) -> Result<Self, RunnerError>;
    pub fn latest_quaternion(&self) -> Option<UnitQuaternion<f32>>;
    pub fn latest_angular_velocity(&self) -> Option<Vector3<f32>>;
    pub fn stop(&mut self);
}

pub enum RunnerError {
    NotFound,
    Other(String),
}
```

### Step 3: lib.rs C API

Full text of `src/lib.rs`:

```rust
//! `libxreal_imu` — C-shaped FFI surface around the POC's IMU + fusion
//! pipeline. Intended consumer is a Swift app that polls the latest fused
//! orientation per rendered frame; the Rust side runs a ~1 kHz IMU thread
//! internally and just exposes the most recent value.
//!
//! See `include/xreal_imu.h` for the canonical C-side documentation
//! (quaternion order, axis convention, return codes, thread-safety).

pub mod fusion;
pub mod runner;

use std::os::raw::c_int;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Mutex;

use crate::fusion::MagMode;
use crate::runner::{Runner, RunnerError};

static RUNNER: Mutex<Option<Runner>> = Mutex::new(None);

fn lock_runner() -> std::sync::MutexGuard<'static, Option<Runner>> {
    match RUNNER.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn xreal_init() -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let mut guard = lock_runner();
        if guard.is_some() { return -1; }
        match Runner::start(MagMode::OnUncalibrated) {
            Ok(r) => { *guard = Some(r); 0 }
            Err(RunnerError::NotFound) => -2,
            Err(RunnerError::Other(msg)) => {
                eprintln!("[xreal-imu] init failed: {msg}");
                -3
            }
        }
    })).unwrap_or(-3)
}

#[unsafe(no_mangle)]
pub extern "C" fn xreal_get_orientation(out: *mut f32) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() { return -3; }
        let guard = lock_runner();
        let runner = match guard.as_ref() {
            Some(r) => r,
            None => return -1,
        };
        let q = match runner.latest_quaternion() {
            Some(q) => q,
            None => return -4,
        };
        unsafe {
            *out.add(0) = q.w;
            *out.add(1) = q.i;
            *out.add(2) = q.j;
            *out.add(3) = q.k;
        }
        0
    })).unwrap_or(-3)
}

#[unsafe(no_mangle)]
pub extern "C" fn xreal_get_angular_velocity(out: *mut f32) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() { return -3; }
        let guard = lock_runner();
        let runner = match guard.as_ref() {
            Some(r) => r,
            None => return -1,
        };
        let v = match runner.latest_angular_velocity() {
            Some(v) => v,
            None => return -4,
        };
        unsafe {
            *out.add(0) = v.x;
            *out.add(1) = v.y;
            *out.add(2) = v.z;
        }
        0
    })).unwrap_or(-3)
}

#[unsafe(no_mangle)]
pub extern "C" fn xreal_shutdown() -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let mut guard = lock_runner();
        if let Some(mut r) = guard.take() {
            r.stop();
        }
        0
    })).unwrap_or(-3)
}
```

Decision points:

- **Static-mutex pattern.** `static RUNNER: Mutex<Option<Runner>>` uses
  the stable const `Mutex::new`. Single allocation, no `OnceLock`
  needed.
- **Poisoned-lock recovery.** Recovering through `into_inner()` is safe
  here — the only invariant on `Option<Runner>` is "if it's Some, the
  Runner is alive", and a panic inside one of the FFI entry points
  doesn't mutate the Option in a way that breaks that.
- **Panic boundary.** Every entry point wraps its body in
  `catch_unwind(AssertUnwindSafe(…))` and maps a panic to rc=-3.
  Letting Rust panics unwind across the C boundary is UB.
  `AssertUnwindSafe` is required because `MutexGuard` is `!UnwindSafe`
  by default.
- **`#[unsafe(no_mangle)]`.** Edition 2024 made `#[no_mangle]` an unsafe
  attribute; this is just the new syntax for the same export.
- **Null-pointer handling.** `out.is_null()` check returns rc=-3 — the
  header documents that null is a generic error, not a separate code,
  to avoid widening the return-code enum for one trivial guard.

### Step 4: C header

Hand-written at `include/xreal_imu.h`. cbindgen would be overkill for
four functions and would add a build dependency. Header documents:

- Quaternion order: **WXYZ (scalar-first)**, verified against
  fusion-ahrs's source — the doc comments at
  `ahrs.rs:23` ("Current orientation quaternion (WXYZ format)") and
  `ahrs.rs:506` ("Unit quaternion representing device orientation
  (WXYZ format)") state this explicitly. No conversion happens between
  the AHRS output and the FFI: `out[0]=q.w, out[1]=q.i, out[2]=q.j,
  out[3]=q.k` via nalgebra's named accessors.
- Angular velocity: **rad/s** in the body frame produced by the
  ar-drivers nreal_air parser (which applies its own raw→body remap;
  see `vendor/ar-drivers/src/nreal_air.rs:363-368`). Axis labels
  relative to the glasses are not separately characterised in this
  POC and are flagged as an open question for POC 3B / 3.
- Return codes:
  `0` ok • `-1` not initialised (or already initialised, for init) •
  `-2` glasses not found (init only) • `-3` generic error / null
  pointer / panic • `-4` no samples yet.
- Thread-safety: getters are safe to call from any thread concurrently
  with each other; init/shutdown are NOT concurrency-safe with the
  getters or with each other. Shutdown is idempotent.

### Step 5: Test

`src/bin/lib-test.rs`. Drives the four-function lifecycle:

1. `xreal_init()` → expect 0.
2. Sleep 1 s.
3. Loop 5 s, every 100 ms call `xreal_get_orientation` and print the
   four floats.
4. Call `xreal_get_angular_velocity` once.
5. `xreal_shutdown()` → expect 0.
6. `xreal_init()` again → expect 0 (proves shutdown was clean).
7. `xreal_shutdown()` → expect 0.

The bin calls the entry points through their public Rust paths
(`use xreal_imu::xreal_init; …`) rather than through redeclared
`extern "C"` prototypes. Initial attempt used `extern "C"` blocks but
the linker couldn't find the symbols — cargo doesn't pull a sibling
package's rlib into a bin's link line unless the bin actually
references the lib through a Rust path. Going through the Rust paths
exercises the same `#[unsafe(no_mangle)] pub extern "C" fn` bodies; the
**C-linkage side of the contract** is verified independently by the
`nm` check in step 6 (the four symbols are exported with the correct
underscored C names).

### Step 6: Verify build

`cargo build --release` produces:

```
target/release/libxreal_imu.dylib   805 792 bytes
target/release/libxreal_imu.a    19 207 920 bytes
target/release/xreal-imu-poc        858 592 bytes
target/release/enumerate            458 512 bytes
target/release/xreal-set-mode       838 944 bytes
target/release/lib-test             883 760 bytes
```

`nm -gU target/release/libxreal_imu.dylib | grep xreal_`:

```
000000000000279c T _xreal_get_angular_velocity
000000000000294c T _xreal_get_orientation
0000000000002af8 T _xreal_init
0000000000002d68 T _xreal_shutdown
```

All four C symbols exported with `T` (external text) at the expected
underscored names. All three existing binaries still build.

## C API documented

```c
int xreal_init(void);
int xreal_get_orientation(float *out);   /* 4 floats, WXYZ */
int xreal_get_angular_velocity(float *out); /* 3 floats, rad/s body x/y/z */
int xreal_shutdown(void);
```

- Quaternion order: **WXYZ (scalar-first)**, identical to fusion-ahrs
  native output, no conversion at the FFI.
- Angular velocity: **rad/s**, body-frame X/Y/Z as produced by the
  nreal_air parser's axis remap. The remap (see
  `vendor/ar-drivers/src/nreal_air.rs:363-368`) is the device's raw
  axes mapped to the body frame; the absolute mapping (head-right /
  head-up / head-forward) isn't separately verified yet.
- Return codes:
  `0` success •
  `-1` not initialised / already initialised •
  `-2` glasses not found (init only) •
  `-3` generic error including null pointer and caught panic •
  `-4` no samples received yet — call again in a few ms.
- Thread-safety: getters concurrency-safe; init+shutdown are not.
  Shutdown is idempotent.

## Test output

Run on the M-series Mac, Air 2 Pro plugged in and unfolded, after a
clean `cargo build --release`:

```
lib-test: calling xreal_init()
  -> rc = 0
lib-test: sleeping 1s to let the AHRS warm up
lib-test: polling orientation every 100ms for 5s
  q = [w -0.2434, x +0.2401, y +0.7129, z -0.6122]
  q = [w -0.2506, x +0.2486, y +0.7103, z -0.6090]
  q = [w -0.2534, x +0.2521, y +0.7091, z -0.6077]
  q = [w -0.2536, x +0.2520, y +0.7092, z -0.6077]
  q = [w -0.2541, x +0.2526, y +0.7090, z -0.6074]
  q = [w -0.2587, x +0.2581, y +0.7071, z -0.6054]
  q = [w -0.2609, x +0.2605, y +0.7061, z -0.6045]
  q = [w -0.2627, x +0.2627, y +0.7053, z -0.6038]
  q = [w -0.2640, x +0.2644, y +0.7047, z -0.6031]
  q = [w -0.2644, x +0.2647, y +0.7046, z -0.6030]
  q = [w -0.2615, x +0.2614, y +0.7058, z -0.6043]
  q = [w -0.2609, x +0.2608, y +0.7061, z -0.6045]
  q = [w -0.2619, x +0.2619, y +0.7056, z -0.6041]
  q = [w -0.2605, x +0.2601, y +0.7063, z -0.6047]
  q = [w -0.2606, x +0.2604, y +0.7062, z -0.6046]
  q = [w -0.2591, x +0.2585, y +0.7069, z -0.6053]
  q = [w -0.2590, x +0.2584, y +0.7069, z -0.6053]
  q = [w -0.2593, x +0.2588, y +0.7068, z -0.6052]
  q = [w -0.2598, x +0.2594, y +0.7066, z -0.6049]
  q = [w -0.2595, x +0.2591, y +0.7067, z -0.6051]
  q = [w -0.2596, x +0.2592, y +0.7067, z -0.6051]
  q = [w -0.2594, x +0.2589, y +0.7067, z -0.6051]
  q = [w -0.2593, x +0.2588, y +0.7068, z -0.6052]
  q = [w -0.2593, x +0.2589, y +0.7068, z -0.6052]
  q = [w -0.2591, x +0.2586, y +0.7069, z -0.6053]
  q = [w -0.2587, x +0.2581, y +0.7070, z -0.6054]
  q = [w -0.2585, x +0.2579, y +0.7071, z -0.6055]
  q = [w -0.2587, x +0.2581, y +0.7071, z -0.6054]
  q = [w -0.2588, x +0.2582, y +0.7070, z -0.6054]
  q = [w -0.2586, x +0.2579, y +0.7071, z -0.6055]
  q = [w -0.2584, x +0.2578, y +0.7072, z -0.6056]
  q = [w -0.2584, x +0.2577, y +0.7072, z -0.6056]
  q = [w -0.2579, x +0.2572, y +0.7074, z -0.6058]
  q = [w -0.2578, x +0.2571, y +0.7074, z -0.6058]
  q = [w -0.2579, x +0.2572, y +0.7074, z -0.6058]
  q = [w -0.2584, x +0.2577, y +0.7072, z -0.6056]
  q = [w -0.2580, x +0.2573, y +0.7073, z -0.6057]
  q = [w -0.2578, x +0.2571, y +0.7074, z -0.6058]
  q = [w -0.2582, x +0.2576, y +0.7072, z -0.6056]
  q = [w -0.2580, x +0.2573, y +0.7073, z -0.6057]
  q = [w -0.2580, x +0.2573, y +0.7073, z -0.6057]
  q = [w -0.2583, x +0.2576, y +0.7072, z -0.6056]
  q = [w -0.2586, x +0.2580, y +0.7071, z -0.6055]
  q = [w -0.2588, x +0.2583, y +0.7070, z -0.6054]
  q = [w -0.2590, x +0.2584, y +0.7069, z -0.6053]
  q = [w -0.2591, x +0.2585, y +0.7069, z -0.6053]
  q = [w -0.2590, x +0.2584, y +0.7069, z -0.6053]
  q = [w -0.2592, x +0.2587, y +0.7068, z -0.6052]
  q = [w -0.2591, x +0.2586, y +0.7068, z -0.6053]
polled: 49 ok, 0 waiting
lib-test: xreal_get_angular_velocity() -> rc 0, v = [-0.0056, +0.0005, +0.0009] rad/s
lib-test: calling xreal_shutdown()
  -> rc = 0
lib-test: verifying second init succeeds (proves shutdown was clean)
  -> rc = 0
lib-test: final xreal_shutdown() -> rc = 0
lib-test: done
```

Read of this output:

- **49 / 50 polls succeeded, 0 returned -4.** The 1 s sleep is enough
  for the AHRS to start producing values. With a shorter pre-poll
  delay we'd see a few `-4`s at the start; the API contract for that
  case is exercised in the function body but didn't fire in this run.
- **Quaternion values changed throughout the window**, drifting
  smoothly from `[-0.2434, +0.2401, +0.7129, -0.6122]` toward
  `[-0.2591, +0.2586, +0.7068, -0.6053]` over the 5 s. The variation
  is the AHRS still converging from its identity initial state with
  the glasses sitting at rest; the glasses were not vigorously moved
  during this particular run, so this output proves the read-path is
  alive but does **not** independently demonstrate motion sensitivity.
  POC 1.5's CLI test bench already covers the motion-response side of
  the fusion code, and that's the same `FusionPipeline` instance.
- **Angular velocity at rest reads ≈ -0.006 / +0.0005 / +0.0009 rad/s**
  — consistent with the ~0.005 rad/s gyro bias measured in POC 1.
- **Shutdown + re-init worked.** Second `xreal_init` returned 0, second
  `xreal_shutdown` returned 0. No leaked thread, no held device handle.

## Surprises

- **Sibling bins don't auto-link the lib's rlib.** First attempt at
  `lib-test` used `extern "C"` declarations for the four entry points
  (mirroring how a C consumer would call them) and the linker reported
  all four as undefined. Cargo only adds the lib crate to a sibling
  bin's link line when the bin actually references the lib through a
  Rust path. Fix was to switch the bin to import the entry points via
  their public Rust paths. The C-linkage side of the API is still
  proven by the `nm` check (step 6) — the lib's `.dylib` exports the
  four symbols with the expected underscored C names. Worth noting for
  POC 3A-Swift: from Xcode the consumer is genuinely C (Swift import →
  bridging header → libxreal_imu.dylib), so this linker quirk won't
  apply there.
- **`#[no_mangle]` is unsafe in edition 2024.** Required the new
  `#[unsafe(no_mangle)]` syntax. Same semantics; just a syntactic
  change.
- **CLI rewire was a scope deviation, not a free refactor.** The plan
  said "use this same struct so we have one source of truth" but the
  CLI's interactive UX (mag-span quality, adaptive settle, per-tick
  drift) depends on per-sample observability of `FusionPipeline` that
  the `Runner` deliberately hides from Swift. Asked for guidance
  mid-task; confirmed the CLI stays as-is. The one-source-of-truth
  goal is still met at the `FusionPipeline` level (single module,
  consumed by both `main.rs` and `runner.rs`).
- **fusion-ahrs takes deg/s but the project feeds it rad/s.** This is
  a pre-existing inconsistency from POC 1.5 — `ar-drivers`'
  `nreal_air` parser emits gyro in radians/second
  (`vendor/ar-drivers/src/nreal_air.rs:366-368` apply `.to_radians()`),
  and `fusion-ahrs`'s `Ahrs::update` documents gyro as "degrees per
  second" (`ahrs.rs:245`) and internally multiplies by `DEG_TO_RAD`
  before integrating (`ahrs.rs:387`). The POC 1.5 numbers were fine
  because the at-rest gyro is ~0.005 rad/s, the under-integration
  factor of ~57 keeps that well inside what the AHRS's bias estimator
  absorbs, and we never measured under sustained rotation. Out of
  scope for POC 3A — preserving "CLI works exactly as before"
  precludes touching this — but flagged as a known correctness issue
  for POC 3 / 3B before any motion-sensitive feature ships.

## Open questions

- **Body-frame axis labels.** The C header documents angular velocity
  as "body-frame X/Y/Z" but doesn't say which of those is head-right
  vs head-up vs head-forward. The nreal_air parser does an axis remap
  before emit; the convention should be characterised by deliberately
  rotating the glasses about each cardinal head axis and observing
  which gyro component spikes. Same applies for the quaternion: the
  AHRS frame inherits whatever the parser's body frame is. Swift will
  need to know this for world-locking; the answer is a one-page
  experiment, but it isn't done yet.
- **Gyro unit mismatch** (see surprises above) — when do we want to
  fix it? Doing so will materially change the AHRS's response to fast
  motion and could invalidate the POC 1.5 drift numbers, so it should
  be a deliberate POC 3 scope item with its own re-measurement, not a
  drive-by.
- **MagMode for the library**. We hard-coded `OnUncalibrated`. POC 3
  may want this configurable from Swift (e.g. for an offline
  calibration pass), in which case we add a fifth entry point
  `xreal_set_mag_mode(int)` or a richer init.
- **Multi-pair / multi-device.** `xreal_init` opens "any" glasses via
  `any_glasses()`. Multi-device support would need a session handle
  per pair instead of a global mutex, which is a bigger API change —
  fine to defer until there's a concrete reason.
- **Symbol versioning / install_name.** The `.dylib` currently has the
  default install name (its build path). For Xcode consumption we'll
  likely want a fixed `@rpath`-relative install name set via
  `cargo:rustc-cdylib-link-arg=-install_name,@rpath/libxreal_imu.dylib`
  in a `build.rs`. Out of scope for POC 3A; relevant for POC 3A-Swift.

## POC 3A — follow-ups (gyro fix + install_name + axis-probe)

### Gyro unit fix

`src/fusion.rs`, inside `FusionPipeline::update_acc_gyro` (the body
around the three `self.ahrs.update(...)` / `update_no_magnetometer(...)`
call sites). The fix is a one-vector conversion immediately before the
AHRS call; nothing else moves.

Before:

```rust
let gyro_v = Vector3::new(gyro[0], gyro[1], gyro[2]);
let accel_v = Vector3::new(accel[0], accel[1], accel[2]);

match (self.mode, last_raw_mag) {
    (MagMode::Off, _) | (_, None) => {
        self.ahrs.update_no_magnetometer(gyro_v, accel_v, dt);
    }
    (MagMode::OnCalibrated, Some(raw)) => {
        let mag = self.apply_mag(raw, true);
        if mag == Vector3::zeros() {
            self.ahrs.update_no_magnetometer(gyro_v, accel_v, dt);
        } else {
            self.ahrs.update(gyro_v, accel_v, mag, dt);
        }
    }
    (MagMode::OnUncalibrated, Some(raw)) => {
        let mag = self.apply_mag(raw, false);
        self.ahrs.update(gyro_v, accel_v, mag, dt);
    }
}
```

After:

```rust
// ar-drivers' nreal_air parser emits gyro in rad/s (it applies
// `.to_radians()` to the raw counts). fusion-ahrs's `Ahrs::update`
// expects deg/s and internally multiplies by DEG_TO_RAD. Convert
// here so the AHRS integrates the true rotation rate. The FFI
// boundary still reports angular velocity in rad/s — only the
// value handed to the AHRS changes.
let gyro_deg = Vector3::new(
    gyro[0].to_degrees(),
    gyro[1].to_degrees(),
    gyro[2].to_degrees(),
);
let accel_v = Vector3::new(accel[0], accel[1], accel[2]);

match (self.mode, last_raw_mag) {
    (MagMode::Off, _) | (_, None) => {
        self.ahrs.update_no_magnetometer(gyro_deg, accel_v, dt);
    }
    (MagMode::OnCalibrated, Some(raw)) => {
        let mag = self.apply_mag(raw, true);
        if mag == Vector3::zeros() {
            self.ahrs.update_no_magnetometer(gyro_deg, accel_v, dt);
        } else {
            self.ahrs.update(gyro_deg, accel_v, mag, dt);
        }
    }
    (MagMode::OnUncalibrated, Some(raw)) => {
        let mag = self.apply_mag(raw, false);
        self.ahrs.update(gyro_deg, accel_v, mag, dt);
    }
}
```

`runner.rs::run_loop` still snapshots the raw rad/s gyro into the
shared Snapshot, so the FFI contract documented in
`include/xreal_imu.h` is unchanged.

`lib-test` re-run, glasses unfolded at rest, first few orientation
samples after the gyro fix:

```
lib-test: calling xreal_init()
  -> rc = 0
lib-test: sleeping 1s to let the AHRS warm up
lib-test: polling orientation every 100ms for 5s
  q = [w -0.0983, x -0.5068, y -0.8177, z -0.2548]
  q = [w -0.0975, x -0.5070, y -0.8177, z -0.2547]
  q = [w -0.0973, x -0.5080, y -0.8172, z -0.2543]
  q = [w -0.0987, x -0.5087, y -0.8169, z -0.2532]
  q = [w -0.0990, x -0.5083, y -0.8169, z -0.2542]
  ...
  q = [w -0.0984, x -0.5092, y -0.8156, z -0.2566]
  q = [w -0.0987, x -0.5094, y -0.8154, z -0.2567]
polled: 49 ok, 0 waiting
lib-test: xreal_get_angular_velocity() -> rc 0, v = [-0.0014, +0.0001, +0.0041] rad/s
lib-test: calling xreal_shutdown()
  -> rc = 0
lib-test: verifying second init succeeds (proves shutdown was clean)
  -> rc = 0
lib-test: final xreal_shutdown() -> rc = 0
lib-test: done
```

Sanity:
- No NaNs.
- Components are bounded and slowly varying (glasses at rest).
- `w² + x² + y² + z²` ≈ 0.0097 + 0.2595 + 0.6649 + 0.0659 = 1.0000;
  output is still a unit quaternion.
- At-rest gyro reads ≈ -0.001 / +0.0001 / +0.004 rad/s — same order
  of magnitude as the pre-fix run (≈ -0.006 / +0.0005 / +0.001),
  confirming the FFI boundary still emits rad/s (only the AHRS-side
  value changed units).

The orientation values are in a different region of the quaternion
space than the previous run — expected, because the new run captured
a different settled attitude (the glasses were sitting at a
different physical angle on the desk), not because of the unit fix.

### Install name

New file `build.rs` at the project root (3 lines plus blank line):

```rust
fn main() {
    println!("cargo:rustc-cdylib-link-arg=-install_name");
    println!("cargo:rustc-cdylib-link-arg=@rpath/libxreal_imu.dylib");
}
```

`otool -D target/release/libxreal_imu.dylib` before:

```
<repo-root>/poc-rust-drivers/target/release/libxreal_imu.dylib:
<repo-root>/poc-rust-drivers/target/release/deps/libxreal_imu.dylib
```

After:

```
<repo-root>/poc-rust-drivers/target/release/libxreal_imu.dylib:
@rpath/libxreal_imu.dylib
```

The dylib is now relocatable: an Xcode `.app` bundle that embeds it
and sets a matching `@rpath` (typically `@executable_path/../Frameworks`)
will resolve it correctly regardless of where the bundle ends up on
disk.

### axis-probe binary

`src/bin/axis-probe.rs` — full contents:

```rust
//! Streams angular velocity for 30 s. Used to characterise which gyro
//! component corresponds to which head axis (pitch / yaw / roll) by
//! rotating the glasses each cardinal way and watching which value spikes.

use std::thread::sleep;
use std::time::{Duration, Instant};

use xreal_imu::{xreal_get_angular_velocity, xreal_init, xreal_shutdown};

fn main() {
    let rc = xreal_init();
    if rc != 0 {
        eprintln!("xreal_init failed (rc={rc}); glasses unfolded and plugged in?");
        std::process::exit(1);
    }
    sleep(Duration::from_secs(1));

    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(30) {
        let mut v = [0f32; 3];
        let rc = xreal_get_angular_velocity(v.as_mut_ptr());
        let t = start.elapsed().as_secs_f32();
        if rc == 0 {
            println!(
                "t={t:5.1}s  gyro=[{:+7.3}, {:+7.3}, {:+7.3}] rad/s",
                v[0], v[1], v[2]
            );
        } else {
            println!("t={t:5.1}s  rc={rc}");
        }
        sleep(Duration::from_millis(100));
    }

    let rc = xreal_shutdown();
    if rc != 0 {
        eprintln!("xreal_shutdown rc={rc}");
    }
}
```

Build verified: `cargo build --release` finishes clean (only the
unchanged `ar-drivers` `unused_mut` warnings from POC 1.5), and
`target/release/axis-probe` is produced (883 520 bytes). Not yet
executed — the planning session will walk the user through the
physical characterisation interactively.

### Surprises

- None on the install_name side — the two-line `build.rs` did exactly
  what was expected and otool confirms `@rpath/libxreal_imu.dylib`.
- The gyro unit fix is a pure pre-AHRS scalar conversion and didn't
  ripple anywhere — the runner snapshot still reads raw rad/s from
  the AccGyro event, so the FFI contract held without further edits.
  The lib-test output shape (49 ok polls, 0 waiting, valid unit quat,
  clean init/shutdown/init/shutdown lifecycle) is identical to the
  POC 3A baseline; only the converged quaternion region differs, and
  that's attributable to physical orientation between runs, not the
  unit change. The motion-sensitivity check the unit fix actually
  matters for (sustained rotation tracking) needs a separate test —
  this run only verifies no regression at rest.

### Axis characterization

**Result (gyro index → physical axis):**
- gyro[0] (gx) = **pitch** axis, sign: − for first half (top of frame
  tipping toward user / lenses tilting up to ceiling)
- gyro[1] (gy) = **yaw** axis, sign: + for first half (twist that
  swings lenses to user's first-chosen side)
- gyro[2] (gz) = **roll** axis, sign: − for first half (clock-hand
  rotation in vertical plane, user-described direction)

User-frame reference established with the user before testing:
X = user-left↔user-right, Y = vertical (floor↔ceiling), Z =
user-back↔user-front. Yaw = rotation about Y; pitch = rotation about
X; roll = rotation about Z. Glasses were held in a consistent
"about-to-wear" orientation for all rotation tests — lenses facing
forward along −Z, top of frame along +Y, temples extending along ±X.

**Method:** the original "one 30-s recording with three timed
rotation windows" approach failed on the first attempt — the user
could not see the live timer because stdout was redirected to a file,
so the rotations weren't isolated in time and the data was
contaminated by motion across all three nominal windows. Switched to
**four short focused recordings**, one motion type per recording:

1. **Rest baseline** — 5 s, glasses on the desk, untouched.
2. **Yaw** — 8 s, glasses held upright, twist around vertical.
3. **Roll** — 8 s, glasses held upright, sweep like clock hands on a
   wall in front of the user (rotation about depth axis).
4. **Pitch** — 8 s, glasses held upright, tip top toward then away
   (lenses look up to ceiling then down to floor).

`axis-probe` was extended to take an optional duration arg
(`axis-probe [seconds]`, defaults to 30) and to flush stdout per
line so live output through `tee` was visible to the user:
`./target/release/axis-probe 8 2>&1 | tee /tmp/axis-<test>.txt`.

Analysis window for each rotation test is **t = 2.0–6.0 s** —
discards the user's ~2 s pickup-and-position window at the start and
the natural slowdown at the end. Per-axis statistics: peak |g| and
mean |g| over the window. The cleaner discriminator is **mean |g|**
(not peak), because peak is dominated by single-sample spikes at
direction reversals, whereas mean reflects the sustained rotation
rate that actually identifies the rotation axis.

**Peak absolute angular velocity (rad/s) per recording:**

| Test                | gx peak | gy peak | gz peak | Dominant |
|---|---|---|---|---|
| Rest baseline (0-5 s)       | 0.010  | 0.003  | 0.002  | n/a (noise floor) |
| Yaw  (Test 2, 2-6 s)        | 2.993  | **4.711** | 1.763  | gy |
| Roll (Test 4, 2-6 s)        | 2.276  | 1.497  | **3.871** | gz |
| Pitch (Test 3b, 2-6 s)      | **10.119** | 1.723  | 2.285  | gx |

**Mean absolute angular velocity (rad/s) per recording — the
dominance ratio:**

| Test                | mean|gx| | mean|gy| | mean|gz| | Ratio (dom/next) |
|---|---|---|---|---|
| Yaw  (Test 2)       | 0.588 | **1.705** | 0.474 | 2.9× |
| Roll (Test 4)       | 0.638 | 0.432 | **1.373** | 2.1× |
| Pitch (Test 3b)     | **3.566** | 0.615 | 0.657 | 5.4× |

**Sign conventions captured for each test (gyro component range in
the 2-6 s window):**

| Test  | gx range          | gy range          | gz range          |
|---|---|---|---|
| Yaw   | [−1.56, +2.99]    | [−2.96, **+4.71**] | [−1.68, +1.76]    |
| Roll  | [−2.28, +1.10]    | [−1.30, +1.50]    | [**−3.87**, +0.24] |
| Pitch | [**−10.12**, +4.22] | [−1.72, +1.48]   | [−2.29, +1.45]    |

Bolded entries are the dominant-axis extreme during the **first half**
of the back-and-forth motion (before the user reversed direction).
That's the value the sign column in the result block was read from.

**Independent corroboration of gy = yaw.** An additional run was
captured by accident: when the user described "pitch" as a clock-hands
sweep with the clock on the floor, the motion was actually a second
yaw (rotation about a near-vertical axis, in a different glasses
hold). That run is in `/tmp/axis-pitch.txt` (filename historical).
Its peak/mean shape — mean |gy|=2.09 dominant by 2.0× over the next
axis — independently re-confirms gy as the yaw component, even
across a different glasses orientation. The accidental run isn't used
as primary evidence (the hold was inconsistent with the other three
tests) but it agrees.

**Files:** raw captures at `/tmp/axis-rest.txt`, `/tmp/axis-yaw.txt`,
`/tmp/axis-pitch.txt` (the accidental second yaw),
`/tmp/axis-roll.txt`, `/tmp/axis-pitch2.txt` (the clean pitch test).

**Notes for POC 3B:**
- Quaternion order is WXYZ scalar-first (already documented in
  `include/xreal_imu.h`). The angular-velocity-to-axis mapping
  above defines the body frame the quaternion's vector part lives
  in — gx=pitch, gy=yaw, gz=roll matches a body frame with X across
  the temples, Y along the top of the frame (vertical when worn),
  Z along the lens-normal direction.
- Sign caveat: the sign column above is derived from the
  **observed first-half direction** in each test, not from a
  fully characterised right-hand-rule mapping. Before any world-lock
  math relies on a specific sign, do a sanity check: rotate the
  glasses through a known-positive angle about each axis and confirm
  the sign of the gyro integration. The current data is sufficient
  to identify which gyro component is which axis but not to pin
  down handedness with high confidence.
- The pitch test gx peak of 10.12 rad/s is the largest sustained
  rate captured across the four tests; the gyroscope didn't
  saturate (well under the typical ±2000 dps ≈ ±35 rad/s range)
  and the fusion pipeline reported no NaNs.

## POC 3A — sign-handedness closure

The axis-characterisation result above identified which gyro
component is which physical axis (gx=pitch, gy=yaw, gz=roll) but
flagged a sign caveat: "the current data is sufficient to identify
which gyro component is which axis but not to pin down handedness
with high confidence." This closure section runs that sanity check
and writes the result into `include/xreal_imu.h` so POC 3B / the
real app can rely on a fully-documented body-frame convention.

### Header update — body-frame mapping (pre-sign-experiment)

Before running the sign experiment, the body-frame definition and
gyro-index → physical-axis mapping that POC 3A already established
were lifted out of these notes and into the C header's Conventions
block. The previous header wording ("Treat as opaque body-frame
values; the exact axis labels relative to the glasses are not
separately characterised in this POC") was replaced with:

```c
 * Body frame (as worn):
 *   +X = across the temples, user-left → user-right
 *   +Y = vertical, floor → ceiling
 *   +Z = lens-normal, user-back → user-front (out the front of the lenses)
 *
 * Gyro index → physical rotation axis (from POC 3A axis characterisation,
 * mean-|gyro| dominance over the rotation window):
 *   gyro[0] / gx = pitch axis (rotation about +X), dominance ratio 5.4×
 *   gyro[1] / gy = yaw   axis (rotation about +Y), dominance ratio 2.9×
 *   gyro[2] / gz = roll  axis (rotation about +Z), dominance ratio 2.1×
```

### Sign experiment

Three short focused 10-s captures via the existing
`target/release/axis-probe` binary (with the duration arg added in
the POC 3A follow-up). For each capture: the user picked up the
glasses, settled into a known starting hold (lenses facing forward,
temples back toward the user, glasses level), then performed a
single ~90° rotation about one body axis in a clearly-described
direction over ~3 s and held the final pose. The dominant gyro
component's sign during the sustained-rotation portion was then read
off the capture and compared to the right-hand-rule prediction
derived from the body frame above.

Conventions for the predictions: a positive rotation about an axis
A by RHR cycles the other two basis vectors in the order
`A=+X: +Y → +Z`, `A=+Y: +Z → +X`, `A=+Z: +X → +Y` (verified against
the standard rotation-matrix forms, e.g. `R_y(θ) [0,0,1]ᵀ =
[sin θ, 0, cos θ]ᵀ`, which gives `+Z → +X` for small positive θ).

#### Test A — pitch (rotation about +X)

- **Instruction to user:** hold glasses level, lenses forward (away
  from user). Rotate smoothly over ~3 s so that the lenses end up
  pointing straight up at the ceiling (top of frame swings back
  toward user's face, bottom of frame swings forward). Single
  direction, hold final pose.
- **Capture file:** `/tmp/sign-pitch.txt` (10 s).
- **Rotation window in capture:** roughly t = 2.8 s to t = 5.0 s
  (the user picked up + started rotating within the warmup-tail
  rather than waiting for the full 3 s settle).
- **Dominant axis observed:** **gx**, range +0.18 to **+1.79 rad/s**
  during the rotation window, uniformly positive. gy and gz stayed
  within ±0.55 rad/s across the same window (mostly within ±0.2).
- **Motion in body-frame terms:** body +Z (lens-normal) rotated to
  align with world +Y (up). By the +X cycle (+Y → +Z → -Y → -Z),
  the path +Z → +Y is the 90° **negative** direction about +X.
- **RHR-expected sign of gx:** **negative**.
- **Observed sign of gx:** **positive**.
- **Verdict:** gx is **sign-inverted** relative to RHR about +X.

#### Test B — yaw (rotation about +Y)

- **Instruction to user:** hold glasses level, lenses forward.
  Rotate smoothly over ~3 s so that the lenses end up pointing to
  the user's right (right temple swings backward toward the user,
  left temple swings forward across the body). If worn, this is
  "head turns to the right."
- **Capture file:** `/tmp/sign-yaw.txt` (10 s).
- **Rotation window in capture:** roughly t = 1.1 s to t = 3.7 s
  (user got into position faster than the planned 3 s settle).
- **Dominant axis observed:** **gy**, range −0.17 to **−0.985 rad/s**,
  uniformly negative. Peak −0.985 at t = 2.2 s. gx stayed within
  ±0.45, gz within ±0.55 across the rotation window. Sanity check
  on integrated angle: mean |gy| ≈ 0.65 rad/s × 2.6 s ≈ 1.7 rad ≈
  97°, consistent with the user's intended ~90°.
- **Motion in body-frame terms:** body +Z (lens-normal) rotated to
  align with world +X (right). By the +Y cycle (+Z → +X), this is
  the 90° **positive** direction about +Y.
- **RHR-expected sign of gy:** **positive**.
- **Observed sign of gy:** **negative**.
- **Verdict:** gy is **sign-inverted** relative to RHR about +Y.

#### Test C — roll (rotation about +Z)

- **Instruction to user:** hold glasses level, lenses forward.
  Tilt smoothly over ~3 s so that the right lens drops toward the
  floor and the left lens rises toward the ceiling — "head tilts
  onto the right shoulder" if worn.
- **Capture file:** `/tmp/sign-roll.txt` (10 s).
- **Rotation window in capture:** roughly t = 0.0 s to t = 2.6 s
  (user was already rotating when the recording began — pickup +
  rotation were merged into one motion).
- **Dominant axis observed:** **gz**, range −0.10 to **−0.775 rad/s**,
  uniformly negative across the rotation. Peak −0.775 at t = 1.5 s.
  gx stayed within ±0.18, gy within ±0.10 across the same window
  (much smaller than gz, confirming clean rotation about the +Z
  axis). Sanity check: mean |gz| ≈ 0.55 rad/s × 2.6 s ≈ 1.43 rad ≈
  82°, consistent with the user's intended ~90°.
- **Motion in body-frame terms:** body +X (right temple direction)
  rotated to align with world −Y (down). By the +Z cycle (+X → +Y →
  −X → −Y), the path +X → −Y is the 90° **negative** direction
  about +Z.
- **RHR-expected sign of gz:** **negative**.
- **Observed sign of gz:** **negative**.
- **Verdict:** gz **IS RHR-conformant** about +Z.

#### Result summary

| Axis | Test motion | RHR-expected | Observed | Conformant? |
|---|---|---|---|---|
| gx (pitch, +X) | lenses forward → up | − | + | **inverted** |
| gy (yaw, +Y)   | lenses forward → right | + | − | **inverted** |
| gz (roll, +Z)  | right lens drops | − | − | **conformant** |

Two axes inverted (X, Y), one conformant (Z). This mixed result is
consistent with the parser's per-axis remap at
[vendor/ar-drivers/src/nreal_air.rs:363-368](vendor/ar-drivers/src/nreal_air.rs#L363-L368),
which negates the raw X channel and swaps the raw Y ↔ Z channels —
the three axes are not treated symmetrically, so a uniform
"all-inverted" or "all-conformant" outcome wouldn't be expected.

### Sign convention as written into the header

Added directly after the gyro-index → physical-axis mapping block
in `include/xreal_imu.h`, verbatim:

```c
 * Per-axis sign convention relative to right-hand rule (empirical, from
 * the POC 3A sign-handedness experiment):
 *
 *   gx (pitch):  a right-hand-rule positive rotation about body +X
 *                (pitch nose-down if worn — top of frame tipping forward,
 *                lenses rotating toward the floor) produces gx < 0.
 *                gx is SIGN-INVERTED relative to RHR about +X.
 *
 *   gy (yaw):    a right-hand-rule positive rotation about body +Y
 *                (head turning to the user's right when worn — lenses
 *                rotating from forward toward the right temple) produces
 *                gy < 0. gy is SIGN-INVERTED relative to RHR about +Y.
 *
 *   gz (roll):   a right-hand-rule positive rotation about body +Z
 *                (head tilting onto the user's LEFT shoulder when worn —
 *                right temple lifting up, left temple dropping down)
 *                produces gz > 0. gz IS RHR-CONFORMANT about +Z.
 *
 * Summary: the angular velocity is RHR-conformant on Z only; X and Y are
 * sign-inverted relative to RHR. This is a property of the ar-drivers
 * nreal_air parser's raw-to-body remap (one axis negated, two swapped;
 * see vendor/ar-drivers/src/nreal_air.rs:363-368), not of the body frame
 * definition itself.
 *
 * The fused quaternion lives in the same body frame and inherits the
 * same per-axis sign convention as the gyro, because the AHRS integrates
 * the gyro to produce the quaternion's vector part — any sign inversion
 * on a gyro axis carries through to the corresponding quaternion vector
 * component.
```

### Smoke check

`cargo build --release` after the header edits: clean, only the
pre-existing `unused_mut` warnings from `vendor/ar-drivers`, finished
in ~4 s (header-only changes don't trigger Rust recompilation).

`./target/release/lib-test` re-run, glasses unfolded at rest:

```
lib-test: calling xreal_init()
  -> rc = 0
lib-test: sleeping 1s to let the AHRS warm up
lib-test: polling orientation every 100ms for 5s
  q = [w +0.3466, x +0.4011, y +0.6582, z +0.5345]
  q = [w +0.3464, x +0.4009, y +0.6584, z +0.5346]
  q = [w +0.3462, x +0.4011, y +0.6585, z +0.5344]
  q = [w +0.3463, x +0.4010, y +0.6586, z +0.5344]
  q = [w +0.3461, x +0.4008, y +0.6586, z +0.5346]
  ...
  q = [w +0.3465, x +0.4003, y +0.6577, z +0.5359]
  q = [w +0.3464, x +0.4003, y +0.6577, z +0.5359]
  q = [w +0.3465, x +0.4003, y +0.6577, z +0.5359]
polled: 49 ok, 0 waiting
lib-test: xreal_get_angular_velocity() -> rc 0, v = [-0.0060, -0.0003, +0.0004] rad/s
lib-test: calling xreal_shutdown()
  -> rc = 0
lib-test: verifying second init succeeds (proves shutdown was clean)
  -> rc = 0
lib-test: final xreal_shutdown() -> rc = 0
lib-test: done
```

Read of this output:
- All four C functions returned 0 / valid data across the full
  init → poll → angular-velocity → shutdown → init → shutdown
  lifecycle.
- Quaternion is a unit quaternion:
  0.3465² + 0.4003² + 0.6577² + 0.5359² ≈
  0.1201 + 0.1602 + 0.4326 + 0.2872 = 1.0001. ✓
- At-rest angular velocity is `[-0.0060, -0.0003, +0.0004] rad/s` —
  matches POC 1's ~0.005 rad/s worst-axis gyro bias.
- 49 / 50 orientation polls succeeded with 0 `-4 waiting` returns.
- Shutdown + re-init + shutdown all returned 0 — no leaked thread,
  no held device handle.

No regression.

### Status

POC 3A is closed.

- Body-frame definition documented in the header
  (+X = across temples, +Y = vertical, +Z = lens-normal forward).
- Gyro index → physical axis mapping documented in the header
  (gx = pitch, gy = yaw, gz = roll; dominance ratios cited).
- Per-axis sign convention documented in the header relative to
  right-hand rule (X and Y inverted, Z conformant).
- The fused quaternion's vector part inherits the same convention
  from the gyro integration; called out explicitly in the header.

The C header is now a complete contract for POC 3B and the real
app — no remaining unknowns about the body frame or its
conventions. Anything POC 3B needs in terms of "which way is up,
which sign means which rotation" is answerable from the header
alone, without reading these notes.
