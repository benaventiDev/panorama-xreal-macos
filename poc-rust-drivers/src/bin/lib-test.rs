//! End-to-end exerciser for the C API exposed by `libxreal_imu`. Calls the
//! four `extern "C"` entry points through their Rust paths and drives the
//! documented init → poll → shutdown lifecycle against a physically
//! connected pair of glasses.
//!
//! Going through Rust paths (rather than redeclaring them in an `extern "C"`
//! block) keeps cargo's link graph simple — the bin pulls the rlib in
//! automatically. The C-linkage side of the API (no_mangle, extern "C") is
//! independently verified by the `nm` check in step 6 of the plan, so this
//! test still proves the runtime behaviour of the exported surface.
//!
//! POC 3A exit criterion: this prints quaternion values that respond to
//! head motion, runs for ~5 s, exits cleanly, and a second init succeeds.

use std::thread::sleep;
use std::time::{Duration, Instant};

use xreal_imu::{
    xreal_get_angular_velocity, xreal_get_orientation, xreal_init, xreal_shutdown,
};

fn main() {
    println!("lib-test: calling xreal_init()");
    let rc = xreal_init();
    println!("  -> rc = {rc}");
    if rc != 0 {
        eprintln!("init failed (rc={rc}); is the glasses unfolded and plugged in?");
        std::process::exit(1);
    }

    println!("lib-test: sleeping 1s to let the AHRS warm up");
    sleep(Duration::from_secs(1));

    println!("lib-test: polling orientation every 100ms for 5s");
    let start = Instant::now();
    let mut samples_ok = 0u32;
    let mut samples_waiting = 0u32;
    while start.elapsed() < Duration::from_secs(5) {
        let mut q = [0f32; 4];
        let rc = xreal_get_orientation(q.as_mut_ptr());
        match rc {
            0 => {
                samples_ok += 1;
                println!(
                    "  q = [w {:+.4}, x {:+.4}, y {:+.4}, z {:+.4}]",
                    q[0], q[1], q[2], q[3]
                );
            }
            -4 => {
                samples_waiting += 1;
                println!("  q = (warming up, rc=-4)");
            }
            other => {
                eprintln!("  unexpected rc={other}");
            }
        }
        sleep(Duration::from_millis(100));
    }
    println!("polled: {samples_ok} ok, {samples_waiting} waiting");

    let mut v = [0f32; 3];
    let rc = xreal_get_angular_velocity(v.as_mut_ptr());
    println!(
        "lib-test: xreal_get_angular_velocity() -> rc {rc}, v = [{:+.4}, {:+.4}, {:+.4}] rad/s",
        v[0], v[1], v[2]
    );

    println!("lib-test: calling xreal_shutdown()");
    let rc = xreal_shutdown();
    println!("  -> rc = {rc}");

    println!("lib-test: verifying second init succeeds (proves shutdown was clean)");
    let rc = xreal_init();
    println!("  -> rc = {rc}");
    if rc != 0 {
        eprintln!("second init failed (rc={rc}); shutdown was NOT clean");
        std::process::exit(1);
    }
    let rc = xreal_shutdown();
    println!("lib-test: final xreal_shutdown() -> rc = {rc}");

    println!("lib-test: done");
}
