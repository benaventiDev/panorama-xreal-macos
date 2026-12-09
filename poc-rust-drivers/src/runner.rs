use ar_drivers::{ARGlasses, DisplayMode, Error as ArError, GlassesEvent, any_glasses};
use nalgebra::{UnitQuaternion, Vector3};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};

use crate::fusion::{FusionPipeline, MagMode};

/// Commands the FFI sends to the IMU thread. The thread owns the glasses
/// handle (it's moved into `read_event`'s `&mut self`), so any operation
/// that needs to touch the MCU command channel — like `set_display_mode` —
/// has to be funneled through here instead of taking a lock on a shared
/// handle (the thread would hold it during the blocking read).
enum Command {
    SetDisplayMode {
        mode: DisplayMode,
        reply: Sender<Result<(), String>>,
    },
}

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
    linear_accel_earth: Option<Vector3<f32>>,
    timestamp_us: Option<u64>,
}

/// One coherent pose sample: every field comes from the SAME AccGyro event
/// (audit M2 — callers that read orientation and angular velocity through
/// separate getters can pair values from different samples).
#[derive(Clone, Copy)]
pub struct PoseSnapshot {
    /// Body-to-NED rotation, fusion-ahrs native.
    pub quaternion: UnitQuaternion<f32>,
    /// rad/s, ar-drivers body frame (pre-NED-swap) — same contract as
    /// `latest_angular_velocity`.
    pub angular_velocity: Vector3<f32>,
    /// m/s², gravity removed, NED earth frame (x=N, y=E, z=Down).
    pub linear_accel_earth: Vector3<f32>,
    /// Device clock, microseconds.
    pub timestamp_us: u64,
}

/// Owns the glasses handle, the fusion pipeline, and the background IMU thread.
/// One source of truth for the read/fuse loop used by both the CLI binary and
/// the C-API library.
pub struct Runner {
    stop: Arc<AtomicBool>,
    snapshot: Arc<Mutex<Snapshot>>,
    handle: Option<JoinHandle<()>>,
    command_tx: Sender<Command>,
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
        let (command_tx, command_rx) = mpsc::channel::<Command>();

        let thread_stop = Arc::clone(&stop);
        let thread_snapshot = Arc::clone(&snapshot);
        let handle = thread::Builder::new()
            .name("xreal-imu".into())
            .spawn(move || run_loop(glasses, mag_mode, thread_stop, thread_snapshot, command_rx))
            .map_err(|e| RunnerError::Other(format!("spawn imu thread: {e}")))?;

        Ok(Self {
            stop,
            snapshot,
            handle: Some(handle),
            command_tx,
        })
    }

    /// Send a `set_display_mode` to the IMU thread and block until it has
    /// been executed on the glasses. Latency is bounded by the worst-case
    /// `read_event` block (~250 ms) since the command is drained between
    /// reads.
    pub fn set_display_mode(&self, mode: DisplayMode) -> Result<(), String> {
        let (reply_tx, reply_rx) = mpsc::channel();
        self.command_tx
            .send(Command::SetDisplayMode {
                mode,
                reply: reply_tx,
            })
            .map_err(|e| format!("imu thread gone: {e}"))?;
        reply_rx
            .recv()
            .map_err(|e| format!("no reply from imu thread: {e}"))?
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

    /// Snapshot of the most recent full pose (orientation + angular velocity
    /// + earth-frame linear acceleration + device timestamp), all from the
    /// same sample under one lock acquisition. `None` until the first sample.
    pub fn latest_pose(&self) -> Option<PoseSnapshot> {
        let s = *self.snapshot.lock().ok()?;
        Some(PoseSnapshot {
            quaternion: s.quaternion?,
            angular_velocity: s.angular_velocity?,
            linear_accel_earth: s.linear_accel_earth?,
            timestamp_us: s.timestamp_us?,
        })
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
    command_rx: Receiver<Command>,
) {
    let mut pipeline = FusionPipeline::new(mag_mode);
    let mut last_raw_mag: Option<[f32; 3]> = None;

    while !stop.load(Ordering::Acquire) {
        while let Ok(cmd) = command_rx.try_recv() {
            match cmd {
                Command::SetDisplayMode { mode, reply } => {
                    let result = glasses.set_display_mode(mode).map_err(|e| e.to_string());
                    let _ = reply.send(result);
                }
            }
        }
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
                let la = pipeline.earth_acceleration_ms2();
                if let Ok(mut s) = snapshot.lock() {
                    s.quaternion = Some(q);
                    s.angular_velocity = Some(gv);
                    s.linear_accel_earth = Some(la);
                    s.timestamp_us = Some(timestamp);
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
