use ar_drivers::{ARGlasses, Error as ArError, GlassesEvent, any_glasses};
use nalgebra::{UnitQuaternion, Vector3};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};

use crate::fusion::{FusionPipeline, MagMode};

/// Errors `Runner::start` can produce. Kept small and explicit so the C API
/// can map cleanly to integer status codes without losing the "no device"
/// case in a generic Other(_) bucket.
#[derive(Debug)]
pub enum RunnerError {
    NotFound,
    Other(String),
}

impl From<ArError> for RunnerError {
    fn from(e: ArError) -> Self {
        match e {
            ArError::NotFound => RunnerError::NotFound,
            other => RunnerError::Other(other.to_string()),
        }
    }
}

#[derive(Clone, Copy, Default)]
struct Snapshot {
    quaternion: Option<UnitQuaternion<f32>>,
    angular_velocity: Option<Vector3<f32>>,
}

/// Owns the glasses handle, the fusion pipeline, and the background IMU thread.
/// One source of truth for the read/fuse loop used by both the CLI binary and
/// the C-API library.
pub struct Runner {
    stop: Arc<AtomicBool>,
    snapshot: Arc<Mutex<Snapshot>>,
    handle: Option<JoinHandle<()>>,
}

impl Runner {
    /// Open glasses, spawn the IMU thread, return the live runner.
    ///
    /// `mag_mode` selects the fusion-side magnetometer behaviour
    /// (see [`MagMode`]). For the library entry point we default to
    /// `OnUncalibrated`, which the POC 1.5 measurements showed is the
    /// practical sweet spot: locks yaw to magnetic heading, ~3 s settle,
    /// no rotation warmup required, ~0.3° drift over 5 min.
    pub fn start(mag_mode: MagMode) -> Result<Self, RunnerError> {
        let glasses = any_glasses()?;
        let stop = Arc::new(AtomicBool::new(false));
        let snapshot = Arc::new(Mutex::new(Snapshot::default()));

        let thread_stop = Arc::clone(&stop);
        let thread_snapshot = Arc::clone(&snapshot);
        let handle = thread::Builder::new()
            .name("xreal-imu".into())
            .spawn(move || run_loop(glasses, mag_mode, thread_stop, thread_snapshot))
            .map_err(|e| RunnerError::Other(format!("spawn imu thread: {e}")))?;

        Ok(Self {
            stop,
            snapshot,
            handle: Some(handle),
        })
    }

    /// Snapshot of the most recent fused orientation. `None` until the first
    /// `AccGyro` event has been processed.
    pub fn latest_quaternion(&self) -> Option<UnitQuaternion<f32>> {
        self.snapshot.lock().ok()?.quaternion
    }

    /// Snapshot of the most recent gyro reading (rad/s, in the body frame
    /// produced by ar-drivers' nreal_air parser — see notes for the axis
    /// remap). `None` until the first sample.
    pub fn latest_angular_velocity(&self) -> Option<Vector3<f32>> {
        self.snapshot.lock().ok()?.angular_velocity
    }

    /// Signal the thread, join it, drop the glasses handle. Safe to call
    /// once; further calls do nothing.
    pub fn stop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

impl Drop for Runner {
    fn drop(&mut self) {
        self.stop();
    }
}

fn run_loop(
    mut glasses: Box<dyn ARGlasses>,
    mag_mode: MagMode,
    stop: Arc<AtomicBool>,
    snapshot: Arc<Mutex<Snapshot>>,
) {
    let mut pipeline = FusionPipeline::new(mag_mode);
    let mut last_raw_mag: Option<[f32; 3]> = None;

    while !stop.load(Ordering::Acquire) {
        match glasses.read_event() {
            Ok(GlassesEvent::AccGyro {
                accelerometer,
                gyroscope,
                timestamp,
            }) => {
                pipeline.update_acc_gyro(
                    [gyroscope.x, gyroscope.y, gyroscope.z],
                    [accelerometer.x, accelerometer.y, accelerometer.z],
                    timestamp,
                    last_raw_mag,
                );
                let q = pipeline.quaternion();
                let gv = Vector3::new(gyroscope.x, gyroscope.y, gyroscope.z);
                if let Ok(mut s) = snapshot.lock() {
                    s.quaternion = Some(q);
                    s.angular_velocity = Some(gv);
                }
            }
            Ok(GlassesEvent::Magnetometer {
                magnetometer,
                timestamp: _,
            }) => {
                last_raw_mag = Some([magnetometer.x, magnetometer.y, magnetometer.z]);
            }
            Ok(_) => {}
            Err(e) => {
                eprintln!("[xreal-imu] read_event error, thread exiting: {e}");
                break;
            }
        }
    }
}
