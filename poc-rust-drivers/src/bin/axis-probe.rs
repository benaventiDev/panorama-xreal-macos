//! Streams angular velocity for a configurable duration (default 30 s).
//! Used to characterise which gyro component corresponds to which head
//! axis (pitch / yaw / roll) by rotating the glasses each cardinal way
//! and watching which value spikes.
//!
//! Usage: `axis-probe [seconds]` — defaults to 30 if omitted.

use std::io::Write;
use std::thread::sleep;
use std::time::{Duration, Instant};

use xreal_imu::{xreal_get_angular_velocity, xreal_init, xreal_shutdown};

fn main() {
    let secs: u64 = std::env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(30);

    let rc = xreal_init();
    if rc != 0 {
        eprintln!("xreal_init failed (rc={rc}); glasses unfolded and plugged in?");
        std::process::exit(1);
    }
    sleep(Duration::from_secs(1));

    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(secs) {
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
        std::io::stdout().flush().ok();
        sleep(Duration::from_millis(100));
    }

    let rc = xreal_shutdown();
    if rc != 0 {
        eprintln!("xreal_shutdown rc={rc}");
    }
}
