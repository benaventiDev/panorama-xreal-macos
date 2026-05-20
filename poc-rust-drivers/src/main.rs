use ar_drivers::{any_glasses, GlassesEvent};
use xreal_imu::fusion::{FusionPipeline, MagMode};
use std::io::Write;
use std::process::ExitCode;
use std::time::{Duration, Instant};

/// CLI:
///   xreal-imu-poc [--mode raw|fused] [--mag on-cal|on-uncal|off]
///                 [--warmup SECS] [--measure SECS]
///
/// Defaults: `--mode raw` (legacy POC 1 live readout, no fusion). When
/// `--mode fused` is chosen, the program runs a warmup phase prompting
/// the user to rotate the glasses through all orientations, then captures
/// a reference quaternion and prints drift from reference until either the
/// measurement window elapses or the user hits Ctrl+C.
fn main() -> ExitCode {
    let args = Args::parse_from_env();

    let mut glasses = match any_glasses() {
        Ok(g) => g,
        Err(e) => {
            eprintln!("Could not open glasses: {e}");
            eprintln!();
            eprintln!("Things to check on macOS:");
            eprintln!("  - Glasses are unfolded (folded → IMU stream stays asleep).");
            eprintln!("  - Glasses are plugged into a USB-C port that carries data (not power-only).");
            eprintln!("  - If macOS showed an 'Allow accessory to connect' prompt, accept it and re-run.");
            return ExitCode::from(1);
        }
    };

    println!("Connected to glasses.");

    match args.mode {
        Mode::Raw => run_raw(&mut glasses, args.measure),
        Mode::Fused => run_fused(&mut glasses, args.mag, args.warmup, args.measure),
    }
}

#[derive(Clone, Copy)]
enum Mode {
    Raw,
    Fused,
}

struct Args {
    mode: Mode,
    mag: MagMode,
    warmup: Duration,
    measure: Option<Duration>,
}

impl Args {
    fn parse_from_env() -> Self {
        let mut mode = Mode::Raw;
        let mut mag = MagMode::OnCalibrated;
        let mut warmup = Duration::from_secs(45);
        let mut measure: Option<Duration> = None;

        let mut it = std::env::args().skip(1);
        while let Some(arg) = it.next() {
            match arg.as_str() {
                "--mode" => match it.next().as_deref() {
                    Some("raw") => mode = Mode::Raw,
                    Some("fused") => mode = Mode::Fused,
                    other => die(&format!("--mode needs raw|fused, got {other:?}")),
                },
                "--mag" => match it.next().as_deref() {
                    Some("on-cal") => mag = MagMode::OnCalibrated,
                    Some("on-uncal") => mag = MagMode::OnUncalibrated,
                    Some("off") => mag = MagMode::Off,
                    other => die(&format!("--mag needs on-cal|on-uncal|off, got {other:?}")),
                },
                "--warmup" => warmup = parse_secs(it.next().as_deref(), "--warmup"),
                "--measure" => measure = Some(parse_secs(it.next().as_deref(), "--measure")),
                "-h" | "--help" => {
                    println!("usage: xreal-imu-poc [--mode raw|fused] [--mag on-cal|on-uncal|off]");
                    println!("                     [--warmup SECS] [--measure SECS]");
                    std::process::exit(0);
                }
                other => die(&format!("unknown arg: {other}")),
            }
        }

        // Legacy env var, kept so existing POC 1 invocations still work.
        if measure.is_none() {
            if let Some(s) = std::env::var("XREAL_POC_DURATION").ok() {
                if let Ok(n) = s.parse::<u64>() {
                    measure = Some(Duration::from_secs(n));
                }
            }
        }

        Self {
            mode,
            mag,
            warmup,
            measure,
        }
    }
}

fn parse_secs(s: Option<&str>, name: &str) -> Duration {
    match s.and_then(|s| s.parse::<u64>().ok()) {
        Some(n) => Duration::from_secs(n),
        None => die(&format!("{name} needs a positive integer (seconds)")),
    }
}

fn die(msg: &str) -> ! {
    eprintln!("{msg}");
    std::process::exit(2);
}

// ---------------------------------------------------------------------------
// Raw mode — unchanged from POC 1, plus mag stats now that the parser emits.
// ---------------------------------------------------------------------------

fn run_raw(glasses: &mut Box<dyn ar_drivers::ARGlasses>, max_duration: Option<Duration>) -> ExitCode {
    println!("Mode: raw. Press Ctrl+C to stop.");
    println!();

    let start = Instant::now();
    let mut last_print = Instant::now();
    let mut total_accgyro: u64 = 0;
    let mut total_mag: u64 = 0;
    let mut first_mag_at: Option<Instant> = None;
    let mut last_mag_at: Option<Instant> = None;
    let mut accgyro_window: std::collections::VecDeque<Instant> = Default::default();
    let mut last_accel = [0f32; 3];
    let mut last_gyro = [0f32; 3];
    let mut last_mag = [0f32; 3];
    let window = Duration::from_secs(10);

    loop {
        if let Some(limit) = max_duration {
            if start.elapsed() >= limit {
                let elapsed = start.elapsed().as_secs_f32();
                println!();
                println!();
                println!("=== Summary after {elapsed:.1} s ===");
                println!("Total acc/gyro samples : {total_accgyro}");
                println!("Total mag samples      : {total_mag}");
                println!("Average acc/gyro rate  : {:.1} Hz", total_accgyro as f32 / elapsed);
                println!("Average mag rate       : {:.1} Hz", total_mag as f32 / elapsed);
                println!(
                    "Last accel (m/s^2)     : [{:+.3}, {:+.3}, {:+.3}]",
                    last_accel[0], last_accel[1], last_accel[2]
                );
                println!(
                    "Last gyro (rad/s)      : [{:+.3}, {:+.3}, {:+.3}]",
                    last_gyro[0], last_gyro[1], last_gyro[2]
                );
                println!(
                    "Last mag (raw)         : [{:+.3}, {:+.3}, {:+.3}]",
                    last_mag[0], last_mag[1], last_mag[2]
                );
                return ExitCode::SUCCESS;
            }
        }
        match glasses.read_event() {
            Ok(GlassesEvent::AccGyro { accelerometer, gyroscope, timestamp: _ }) => {
                let now = Instant::now();
                last_accel = [accelerometer.x, accelerometer.y, accelerometer.z];
                last_gyro = [gyroscope.x, gyroscope.y, gyroscope.z];
                accgyro_window.push_back(now);
                while let Some(&t) = accgyro_window.front() {
                    if now.duration_since(t) > window {
                        accgyro_window.pop_front();
                    } else {
                        break;
                    }
                }
                total_accgyro += 1;

                if now.duration_since(last_print) >= Duration::from_millis(200) {
                    let oldest_age = accgyro_window
                        .front()
                        .map(|t| now.duration_since(*t).as_secs_f32())
                        .unwrap_or(0.0);
                    let rate = if oldest_age > 0.5 {
                        accgyro_window.len() as f32 / oldest_age
                    } else {
                        0.0
                    };
                    let mag_rate = match (first_mag_at, last_mag_at) {
                        (Some(f), Some(l)) if l > f && total_mag > 1 => {
                            let span = l.duration_since(f).as_secs_f32();
                            if span > 0.0 { (total_mag - 1) as f32 / span } else { 0.0 }
                        }
                        _ => 0.0,
                    };
                    let uptime = now.duration_since(start).as_secs();
                    print!(
                        "\rt={uptime:4}s  acc/gyro≈{rate:6.1}Hz  mag≈{mag_rate:6.1}Hz  \
                         acc=[{ax:+7.3},{ay:+7.3},{az:+7.3}]  \
                         gyro=[{gx:+7.3},{gy:+7.3},{gz:+7.3}]  \
                         mag=[{mx:+7.0},{my:+7.0},{mz:+7.0}]   ",
                        ax = last_accel[0], ay = last_accel[1], az = last_accel[2],
                        gx = last_gyro[0],  gy = last_gyro[1],  gz = last_gyro[2],
                        mx = last_mag[0],   my = last_mag[1],   mz = last_mag[2],
                    );
                    std::io::stdout().flush().ok();
                    last_print = now;
                }
            }
            Ok(GlassesEvent::Magnetometer { magnetometer, timestamp: _ }) => {
                let now = Instant::now();
                if first_mag_at.is_none() { first_mag_at = Some(now); }
                last_mag_at = Some(now);
                total_mag += 1;
                last_mag = [magnetometer.x, magnetometer.y, magnetometer.z];
            }
            Ok(_) => {}
            Err(e) => {
                eprintln!("\nread_event error after {total_accgyro} a/g samples, {total_mag} mag: {e}");
                return ExitCode::from(2);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Fused mode — warmup, reference capture, drift measurement.
// ---------------------------------------------------------------------------

fn run_fused(
    glasses: &mut Box<dyn ar_drivers::ARGlasses>,
    mag: MagMode,
    warmup: Duration,
    measure: Option<Duration>,
) -> ExitCode {
    let mag_label = match mag {
        MagMode::OnCalibrated => "on-calibrated",
        MagMode::OnUncalibrated => "on-uncalibrated",
        MagMode::Off => "off",
    };
    println!("Mode: fused.  Mag: {mag_label}.");
    if mag == MagMode::OnCalibrated {
        println!("WARMUP {} s — ROTATE THE GLASSES THROUGH ALL ORIENTATIONS NOW.", warmup.as_secs());
        println!("  pitch up/down, yaw left/right, roll left/right — keep going until prompted.");
    } else {
        println!("Skipping iron calibration. Holding glasses still during this period is fine.");
    }
    println!();

    let mut pipeline = FusionPipeline::new(mag);
    let start = Instant::now();
    let mut last_print = Instant::now();
    let mut last_raw_mag: Option<[f32; 3]> = None;
    let mut accgyro_count: u64 = 0;
    let mut mag_count: u64 = 0;

    // Phase 1: warmup. Feed everything into the pipeline so the calibrator
    // (when active) accumulates samples and AHRS settles. Print a live rotating
    // status banner so the user knows it's running.
    loop {
        if start.elapsed() >= warmup {
            break;
        }
        if !pump(glasses, &mut pipeline, &mut last_raw_mag, &mut accgyro_count, &mut mag_count) {
            return ExitCode::from(2);
        }
        let now = Instant::now();
        if now.duration_since(last_print) >= Duration::from_millis(250) {
            let q = pipeline.quaternion();
            let (roll, pitch, yaw) = q.euler_angles();
            let spans = pipeline.mag_spans();
            // Iron calibration is meaningful only when each axis sweeps far
            // beyond at-rest noise (~1k LSB). Use 4k as a soft "good" floor:
            // it's well above noise but still achievable in 30s of rotation.
            const GOOD_SPAN: f32 = 4000.0;
            let q_x = (spans.x / GOOD_SPAN * 100.0).min(999.0);
            let q_y = (spans.y / GOOD_SPAN * 100.0).min(999.0);
            let q_z = (spans.z / GOOD_SPAN * 100.0).min(999.0);
            let remaining = warmup.saturating_sub(start.elapsed()).as_secs();
            print!(
                "\r[warmup] {:3}s left  euler=[r{:+6.1}° p{:+6.1}° y{:+6.1}°]  \
                 mag-span=[{:5.0}|{:5.0}|{:5.0}] quality=[{:3.0}%|{:3.0}%|{:3.0}%]   ",
                remaining,
                roll.to_degrees(), pitch.to_degrees(), yaw.to_degrees(),
                spans.x, spans.y, spans.z,
                q_x, q_y, q_z,
            );
            std::io::stdout().flush().ok();
            last_print = now;
        }
    }

    println!();
    println!();
    println!("Warmup done. Acc/gyro samples: {accgyro_count}  Mag samples: {mag_count}");
    if mag == MagMode::OnCalibrated {
        let spans = pipeline.mag_spans();
        println!("Mag spans after warmup: x={:.0} y={:.0} z={:.0}", spans.x, spans.y, spans.z);
        println!("(Spans should each be much larger than at-rest noise of ~1k LSB.)");
    }

    // Phase 2: settle. After vigorous rotation the AHRS can take 20–30 s to
    // converge to a stable attitude even with the device physically still,
    // because internal gains are still recovering from accel/mag rejection
    // during fast motion. Wait until the quaternion stops moving (or a hard
    // cap), then snapshot the reference.
    println!();
    println!("Place glasses at rest NOW. Waiting for AHRS to settle…");
    let settle_start = Instant::now();
    let settle_hard_cap = Duration::from_secs(60);
    let stability_window = Duration::from_secs(3);
    let stability_threshold_deg: f32 = 0.1;
    let mut window_start_q = pipeline.quaternion();
    let mut window_start_at = Instant::now();
    last_print = Instant::now();

    loop {
        if !pump(glasses, &mut pipeline, &mut last_raw_mag, &mut accgyro_count, &mut mag_count) {
            return ExitCode::from(2);
        }
        let now = Instant::now();
        let q_now = pipeline.quaternion();
        let drift_in_window = drift_angle_deg(window_start_q, q_now);

        // Restart the window whenever the quaternion moves more than the
        // threshold within it. When the window completes without breach, we
        // declare the AHRS settled.
        if drift_in_window > stability_threshold_deg {
            window_start_q = q_now;
            window_start_at = now;
        }

        if now.duration_since(last_print) >= Duration::from_millis(500) {
            let elapsed = settle_start.elapsed().as_secs();
            let stable_for = now.duration_since(window_start_at).as_secs_f32();
            print!(
                "\r[settle] {elapsed:3}s elapsed  drift-in-{:1.0}s={:.3}°  stable-for={stable_for:.1}s   ",
                stability_window.as_secs_f32(),
                drift_in_window,
            );
            std::io::stdout().flush().ok();
            last_print = now;
        }

        let stable = now.duration_since(window_start_at) >= stability_window;
        if stable || settle_start.elapsed() >= settle_hard_cap {
            if !stable {
                println!("\nWARNING: settle hard-cap reached ({} s) before AHRS reached stability threshold.",
                    settle_hard_cap.as_secs());
            }
            break;
        }
    }

    let ref_q = pipeline.quaternion();
    let (rr, rp, ry) = ref_q.euler_angles();
    println!();
    println!(
        "Reference quaternion captured after {:.1}s settle: euler=[r{:+6.1}° p{:+6.1}° y{:+6.1}°]",
        settle_start.elapsed().as_secs_f32(),
        rr.to_degrees(), rp.to_degrees(), ry.to_degrees()
    );
    println!();

    // Phase 3: drift measurement.
    let measure = measure.unwrap_or(Duration::from_secs(60));
    println!("Measuring drift over {} s. Keep glasses still.", measure.as_secs());
    println!();
    let measure_start = Instant::now();
    let mut max_abs = [0f32; 3];
    let mut max_axis_angle = 0f32;
    let mut nan_seen = false;
    last_print = Instant::now();

    while measure_start.elapsed() < measure {
        if !pump(glasses, &mut pipeline, &mut last_raw_mag, &mut accgyro_count, &mut mag_count) {
            return ExitCode::from(2);
        }
        let now = Instant::now();
        if now.duration_since(last_print) >= Duration::from_secs(2) {
            let q_now = pipeline.quaternion();
            let (dr, dp, dy) = drift_degs(ref_q, q_now);
            let total = drift_angle_deg(ref_q, q_now);
            if dr.is_nan() || dp.is_nan() || dy.is_nan() || total.is_nan() {
                nan_seen = true;
            }
            for (i, v) in [dr, dp, dy].iter().enumerate() {
                let a = v.abs();
                if a > max_abs[i] {
                    max_abs[i] = a;
                }
            }
            if total > max_axis_angle {
                max_axis_angle = total;
            }
            let elapsed = measure_start.elapsed().as_secs();
            print!(
                "\rt={elapsed:4}s/{tot:4}s  drift=[Δr{:+6.2}° Δp{:+6.2}° Δy{:+6.2}°]  \
                 axis-angle={:5.2}°  peak={:5.2}°   ",
                dr, dp, dy, total, max_axis_angle,
                tot = measure.as_secs(),
            );
            std::io::stdout().flush().ok();
            last_print = now;
        }
    }

    let q_final = pipeline.quaternion();
    let (dr, dp, dy) = drift_degs(ref_q, q_final);
    let final_axis_angle = drift_angle_deg(ref_q, q_final);
    println!();
    println!();
    println!("=== Fused-mode summary ===");
    println!("Mag mode               : {mag_label}");
    println!("Warmup                 : {} s", warmup.as_secs());
    println!("Measurement window     : {} s", measure.as_secs());
    println!("Acc/gyro samples       : {accgyro_count}");
    println!("Mag samples            : {mag_count}");
    println!(
        "Final drift (euler)    : Δroll {:+.2}°  Δpitch {:+.2}°  Δyaw {:+.2}°",
        dr, dp, dy
    );
    println!(
        "Peak abs drift (euler) : roll {:.2}°  pitch {:.2}°  yaw {:.2}°",
        max_abs[0], max_abs[1], max_abs[2]
    );
    println!(
        "Axis-angle drift       : final {:.2}°  peak {:.2}°",
        final_axis_angle, max_axis_angle
    );
    if nan_seen {
        println!("WARNING: NaN observed in drift readout at least once during measurement.");
    }
    ExitCode::SUCCESS
}

fn pump(
    glasses: &mut Box<dyn ar_drivers::ARGlasses>,
    pipeline: &mut FusionPipeline,
    last_raw_mag: &mut Option<[f32; 3]>,
    accgyro_count: &mut u64,
    mag_count: &mut u64,
) -> bool {
    match glasses.read_event() {
        Ok(GlassesEvent::AccGyro { accelerometer, gyroscope, timestamp }) => {
            pipeline.update_acc_gyro(
                [gyroscope.x, gyroscope.y, gyroscope.z],
                [accelerometer.x, accelerometer.y, accelerometer.z],
                timestamp,
                *last_raw_mag,
            );
            *accgyro_count += 1;
            true
        }
        Ok(GlassesEvent::Magnetometer { magnetometer, timestamp: _ }) => {
            *last_raw_mag = Some([magnetometer.x, magnetometer.y, magnetometer.z]);
            *mag_count += 1;
            true
        }
        Ok(_) => true,
        Err(e) => {
            eprintln!("\nread_event error: {e}");
            false
        }
    }
}

/// Return (Δroll, Δpitch, Δyaw) in degrees of `q` relative to `ref_q`.
fn drift_degs(ref_q: nalgebra::UnitQuaternion<f32>, q: nalgebra::UnitQuaternion<f32>) -> (f32, f32, f32) {
    let delta = ref_q.inverse() * q;
    let (r, p, y) = delta.euler_angles();
    (r.to_degrees(), p.to_degrees(), y.to_degrees())
}

/// Axis-angle magnitude of the delta rotation from `ref_q` to `q`, in degrees.
/// This is the true scalar attitude error and is invariant to the choice of
/// Euler convention — Euler decomposition near gimbal-adjacent reference
/// orientations can magnify small errors into large component readouts.
fn drift_angle_deg(ref_q: nalgebra::UnitQuaternion<f32>, q: nalgebra::UnitQuaternion<f32>) -> f32 {
    let delta = ref_q.inverse() * q;
    delta.angle().to_degrees()
}
