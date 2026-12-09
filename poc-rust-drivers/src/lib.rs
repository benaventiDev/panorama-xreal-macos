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

use ar_drivers::DisplayMode;

use crate::fusion::MagMode;
use crate::runner::{Runner, RunnerError};

/// C-visible pose struct — layout must match `XrealPose` in
/// include/xreal_imu.h exactly. See the header for frame conventions
/// (three DIFFERENT frames: quat body-to-NED, ang vel body, lin accel
/// earth-NED).
#[repr(C)]
pub struct XrealPose {
    /// WXYZ scalar-first, body-to-NED.
    pub quat: [f32; 4],
    /// rad/s, ar-drivers body frame (same contract as
    /// xreal_get_angular_velocity).
    pub ang_vel: [f32; 3],
    /// m/s², gravity removed, NED earth frame (x=North, y=East, z=Down).
    pub lin_accel: [f32; 3],
    /// Device clock, microseconds.
    pub timestamp_us: u64,
}

// Holds the live runner (or None when shut down). All four C entry points
// take this lock briefly; init/shutdown swap the Option, getters only read
// through it.
static RUNNER: Mutex<Option<Runner>> = Mutex::new(None);

/// Pull the lock even if it has been poisoned by a panic in another caller.
/// Recovering the inner data is safe here: the Option<Runner> we guard does
/// not have any invariants a partial mutation would break.
fn lock_runner() -> std::sync::MutexGuard<'static, Option<Runner>> {
    match RUNNER.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    }
}

/// Initialize: open glasses, start IMU + fusion thread.
///
/// Returns:
///   0  on success.
///  -1  if already initialized.
///  -2  if glasses not found.
///  -3  for any other error (including panics in the entry point).
#[unsafe(no_mangle)]
pub extern "C" fn xreal_init() -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let mut guard = lock_runner();
        if guard.is_some() {
            return -1;
        }
        match Runner::start(MagMode::Off) {
            Ok(r) => {
                *guard = Some(r);
                0
            }
            Err(RunnerError::NotFound) => -2,
            Err(RunnerError::Other(msg)) => {
                eprintln!("[xreal-imu] init failed: {msg}");
                -3
            }
        }
    }))
    .unwrap_or(-3)
}

/// Write the latest fused orientation as 4 floats to `out`.
/// Order is WXYZ (scalar-first), matching fusion-ahrs's native convention.
///
/// Returns:
///   0  on success.
///  -1  if not initialized.
///  -3  on null pointer or panic.
///  -4  if no samples received yet (still warming up).
#[unsafe(no_mangle)]
pub extern "C" fn xreal_get_orientation(out: *mut f32) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() {
            return -3;
        }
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
    }))
    .unwrap_or(-3)
}

/// Write the latest angular velocity (rad/s) as 3 floats to `out`,
/// in body-frame X/Y/Z as produced by ar-drivers' nreal_air parser.
///
/// Returns:
///   0  on success.
///  -1  if not initialized.
///  -3  on null pointer or panic.
///  -4  if no samples received yet.
#[unsafe(no_mangle)]
pub extern "C" fn xreal_get_angular_velocity(out: *mut f32) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() {
            return -3;
        }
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
    }))
    .unwrap_or(-3)
}

/// Write the latest full pose (orientation + angular velocity + earth-frame
/// linear acceleration + device timestamp) into `out`. All fields come from
/// the SAME IMU sample under one lock acquisition — the atomic-pair getter
/// recommended by audit M2. See the header for per-field frames and units.
///
/// Returns:
///   0  on success.
///  -1  if not initialized.
///  -3  on null pointer or panic.
///  -4  if no samples received yet.
#[unsafe(no_mangle)]
pub extern "C" fn xreal_get_pose(out: *mut XrealPose) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() {
            return -3;
        }
        let guard = lock_runner();
        let runner = match guard.as_ref() {
            Some(r) => r,
            None => return -1,
        };
        let p = match runner.latest_pose() {
            Some(p) => p,
            None => return -4,
        };
        let q = p.quaternion;
        unsafe {
            (*out).quat = [q.w, q.i, q.j, q.k];
            (*out).ang_vel = [
                p.angular_velocity.x,
                p.angular_velocity.y,
                p.angular_velocity.z,
            ];
            (*out).lin_accel = [
                p.linear_accel_earth.x,
                p.linear_accel_earth.y,
                p.linear_accel_earth.z,
            ];
            (*out).timestamp_us = p.timestamp_us;
        }
        0
    }))
    .unwrap_or(-3)
}

/// Set the glasses' display mode over the MCU control channel.
///
/// `mode`:
///    0 → 2D    (1920x1080, DisplayMode::SameOnBoth)
///    1 → SBS 3D (3840x1080, DisplayMode::Stereo)
///
/// Returns:
///   0  on success.
///  -1  if not initialized.
///  -3  for any other error (unknown mode, hardware error, or panic).
#[unsafe(no_mangle)]
pub extern "C" fn xreal_set_display_mode(mode: c_int) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let display_mode = match mode {
            0 => DisplayMode::SameOnBoth,
            1 => DisplayMode::Stereo,
            _ => return -3,
        };
        let guard = lock_runner();
        let runner = match guard.as_ref() {
            Some(r) => r,
            None => return -1,
        };
        match runner.set_display_mode(display_mode) {
            Ok(()) => 0,
            Err(msg) => {
                eprintln!("[xreal-imu] set_display_mode failed: {msg}");
                -3
            }
        }
    }))
    .unwrap_or(-3)
}

/// Stop the thread, close glasses. Idempotent.
///
/// Returns:
///   0  on success (including when already shut down).
///  -3  on panic.
#[unsafe(no_mangle)]
pub extern "C" fn xreal_shutdown() -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let mut guard = lock_runner();
        if let Some(mut r) = guard.take() {
            r.stop();
        }
        0
    }))
    .unwrap_or(-3)
}
