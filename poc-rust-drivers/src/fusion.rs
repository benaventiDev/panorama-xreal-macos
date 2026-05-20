use fusion_ahrs::{axes_swap, Ahrs, AhrsSettings, AxesAlignment, Convention};
use nalgebra::{UnitQuaternion, Vector3};

/// IMU sample rate in Hz. Used to express AHRS recovery period in seconds.
/// Air 2 Pro emits AccGyro events at ~1 kHz (see project memory / POC notes).
const SAMPLE_RATE_HZ: u32 = 1000;

/// Online hard-iron / soft-iron magnetometer calibrator.
///
/// Ports the running-min/max estimator from the Linux reference driver
/// (`thejackimonster/nrealAirLinuxDriver/.../device3.c`,
/// `iterate_iron_offset_estimation`).
///
/// Hard-iron offset is the midpoint of each axis's observed (min, max).
/// Soft-iron correction is a diagonal scaling that maps half-span to 1.0
/// on each axis, so the calibrated vector has roughly unit magnitude and
/// equal sensitivity per axis. Combined: `calibrated = soft * (raw - hard)`.
pub struct MagCalibrator {
    min: Vector3<f32>,
    max: Vector3<f32>,
    has_sample: bool,
}

impl MagCalibrator {
    pub fn new() -> Self {
        Self {
            min: Vector3::new(f32::INFINITY, f32::INFINITY, f32::INFINITY),
            max: Vector3::new(f32::NEG_INFINITY, f32::NEG_INFINITY, f32::NEG_INFINITY),
            has_sample: false,
        }
    }

    /// Update the running min/max with `raw` and return the calibrated value.
    /// Before enough samples have been seen for a non-degenerate span on every
    /// axis, the calibrated output is zero — `Ahrs::update` treats that as
    /// "ignore mag this tick".
    pub fn update_and_apply(&mut self, raw: Vector3<f32>) -> Vector3<f32> {
        for i in 0..3 {
            if raw[i] < self.min[i] {
                self.min[i] = raw[i];
            }
            if raw[i] > self.max[i] {
                self.max[i] = raw[i];
            }
        }
        self.has_sample = true;

        let half_span = (self.max - self.min) * 0.5;
        // Don't apply until each axis has a non-trivial span; a near-zero
        // half-span would blow up the soft-iron divisor.
        const MIN_HALF_SPAN: f32 = 1.0;
        if half_span.x < MIN_HALF_SPAN
            || half_span.y < MIN_HALF_SPAN
            || half_span.z < MIN_HALF_SPAN
        {
            return Vector3::zeros();
        }
        let hard = (self.max + self.min) * 0.5;
        let centred = raw - hard;
        Vector3::new(
            centred.x / half_span.x,
            centred.y / half_span.y,
            centred.z / half_span.z,
        )
    }

    /// Diagnostic: per-axis spans (max - min).
    pub fn spans(&self) -> Vector3<f32> {
        if self.has_sample {
            self.max - self.min
        } else {
            Vector3::zeros()
        }
    }
}

/// Top-level pipeline that owns the AHRS and (optionally) the mag calibrator.
pub struct FusionPipeline {
    ahrs: Ahrs,
    calibrator: MagCalibrator,
    pub mode: MagMode,
    last_ts_us: Option<u64>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum MagMode {
    /// Run the iron calibrator and feed calibrated mag into AHRS.
    OnCalibrated,
    /// Skip the calibrator. Feed axis-swapped raw mag straight in.
    OnUncalibrated,
    /// Don't feed mag into AHRS at all — gyro+accel only.
    Off,
}

impl FusionPipeline {
    pub fn new(mode: MagMode) -> Self {
        // Match the Linux reference driver
        // (aubreyrjones/nrealAirLinuxDriver, interface_lib/src/device3.c:593-599):
        // NED convention, gain 0.5, 10° accel rejection, 20° mag rejection,
        // 5-second recovery trigger. Per POC 3B axis investigation, NED is the
        // convention that matches the body frame our pipeline delivers to the
        // AHRS once the NzPxNy swap in update_acc_gyro is applied — accel-at-rest
        // becomes (0, 0, -g), exactly what NED expects, so the AHRS rest pose
        // is identity.
        let settings = AhrsSettings {
            convention: Convention::Ned,
            gain: 0.5,
            acceleration_rejection: 10.0,
            magnetic_rejection: 20.0,
            recovery_trigger_period: 5 * SAMPLE_RATE_HZ,
            ..AhrsSettings::default()
        };
        Self {
            ahrs: Ahrs::with_settings(settings),
            calibrator: MagCalibrator::new(),
            mode,
            last_ts_us: None,
        }
    }

    /// Feed one (gyro, accel) sample. Caller passes timestamp in microseconds
    /// (device time) so dt is derived from the device clock, not host wall clock.
    pub fn update_acc_gyro(
        &mut self,
        gyro: [f32; 3],
        accel: [f32; 3],
        ts_us: u64,
        last_raw_mag: Option<[f32; 3]>,
    ) {
        let dt = match self.last_ts_us {
            Some(prev) if ts_us > prev => (ts_us - prev) as f32 * 1e-6,
            _ => 1.0 / 1000.0, // first sample: assume 1 kHz
        };
        self.last_ts_us = Some(ts_us);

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

        // NED alignment swap (POC 3B frame fix). ar-drivers' nreal_air parser
        // delivers gyro/accel in a Y-up body frame: accel-at-rest = (0, +g, 0).
        // The AHRS is configured for NED convention, which expects
        // accel-at-rest = (0, 0, -g). Applying NzPxNy here maps
        // (x, y, z) → (-z, x, -y), so (0, +g, 0) → (0, 0, -g). This also
        // matches the net raw→body pattern of the Linux reference driver
        // (raw (rx,ry,rz) → (-ry,-rx,-rz)) once composed with ar-drivers'
        // own remap. Mag is already in this NED-aligned frame by virtue of
        // the NxNzNy → PzPxPy pair in `apply_mag` (see investigation), so
        // gyro, accel, and mag all reach the AHRS in one consistent frame.
        let gyro_ned = axes_swap(gyro_deg, AxesAlignment::NzPxNy);
        let accel_ned = axes_swap(accel_v, AxesAlignment::NzPxNy);

        match (self.mode, last_raw_mag) {
            (MagMode::Off, _) | (_, None) => {
                self.ahrs.update_no_magnetometer(gyro_ned, accel_ned, dt);
            }
            (MagMode::OnCalibrated, Some(raw)) => {
                let mag = self.apply_mag(raw, true);
                if mag == Vector3::zeros() {
                    self.ahrs.update_no_magnetometer(gyro_ned, accel_ned, dt);
                } else {
                    self.ahrs.update(gyro_ned, accel_ned, mag, dt);
                }
            }
            (MagMode::OnUncalibrated, Some(raw)) => {
                let mag = self.apply_mag(raw, false);
                self.ahrs.update(gyro_ned, accel_ned, mag, dt);
            }
        }
    }

    /// Run the documented axis-swap → (optional) calibration → axis-swap
    /// pipeline. `raw` is the device-frame mag vector emitted by ar-drivers.
    ///
    /// Sequence (from POC 1.5 plan):
    ///   raw → axes_swap(NXNZNY) → MagCalibrator → axes_swap(PZPXPY)
    fn apply_mag(&mut self, raw: [f32; 3], calibrate: bool) -> Vector3<f32> {
        let v = Vector3::new(raw[0], raw[1], raw[2]);
        let swapped_in = axes_swap(v, AxesAlignment::NxNzNy);
        let cal = if calibrate {
            self.calibrator.update_and_apply(swapped_in)
        } else {
            swapped_in
        };
        if cal == Vector3::zeros() {
            return Vector3::zeros();
        }
        axes_swap(cal, AxesAlignment::PzPxPy)
    }

    pub fn quaternion(&self) -> UnitQuaternion<f32> {
        self.ahrs.quaternion()
    }

    pub fn mag_spans(&self) -> Vector3<f32> {
        self.calibrator.spans()
    }
}
