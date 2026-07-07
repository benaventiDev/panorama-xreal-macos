//! Drives `xreal_set_display_mode` against live hardware: init, switch to
//! SBS, wait, switch back to 2D, wait, shutdown. The user can watch
//! System Settings > Displays during the run to confirm the resolution
//! flips on cue (1920x1080 ↔ 3840x1080).
//!
//! Same convention as `lib-test`: goes through the Rust paths of the FFI
//! to keep cargo's link graph simple.

use std::thread::sleep;
use std::time::Duration;

use xreal_imu::{xreal_init, xreal_set_display_mode, xreal_shutdown};

fn main() {
    println!("display-mode-test: xreal_init()");
    let rc = xreal_init();
    println!("  -> rc = {rc}");
    if rc != 0 {
        eprintln!("init failed (rc={rc}); is the glasses unfolded and plugged in?");
        std::process::exit(1);
    }

    sleep(Duration::from_millis(500));

    println!("display-mode-test: xreal_set_display_mode(1) [SBS 3D]");
    let rc = xreal_set_display_mode(1);
    println!("  -> rc = {rc}");
    if rc != 0 {
        eprintln!("set SBS failed; aborting");
        let _ = xreal_shutdown();
        std::process::exit(1);
    }
    println!("set to SBS — check System Settings > Displays: glasses should now show 3840x1080");
    sleep(Duration::from_secs(12));

    println!("display-mode-test: xreal_set_display_mode(0) [2D]");
    let rc = xreal_set_display_mode(0);
    println!("  -> rc = {rc}");
    if rc != 0 {
        eprintln!("set 2D failed");
    } else {
        println!("set to 2D — glasses should be back to 1920x1080");
    }
    sleep(Duration::from_secs(12));

    println!("display-mode-test: xreal_shutdown()");
    let rc = xreal_shutdown();
    println!("  -> rc = {rc}");

    println!("display-mode-test: done");
}
