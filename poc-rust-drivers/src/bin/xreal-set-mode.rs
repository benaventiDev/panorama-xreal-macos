use ar_drivers::{any_glasses, DisplayMode};

fn main() {
    let arg = std::env::args().nth(1).unwrap_or_default();
    let target = match arg.as_str() {
        "sbs" => DisplayMode::Stereo,
        "2d" => DisplayMode::SameOnBoth,
        other => {
            eprintln!("usage: xreal-set-mode <sbs|2d>");
            if !other.is_empty() {
                eprintln!("unknown mode: {other:?}");
            }
            std::process::exit(2);
        }
    };

    let mut glasses = match any_glasses() {
        Ok(g) => g,
        Err(e) => {
            eprintln!("could not open glasses: {e} (are they plugged in and unfolded?)");
            std::process::exit(1);
        }
    };

    println!("device: {}", glasses.name());
    match glasses.get_display_mode() {
        Ok(m) => println!("before: {m:?}"),
        Err(e) => eprintln!("get_display_mode before failed: {e}"),
    }

    if let Err(e) = glasses.set_display_mode(target) {
        eprintln!("set_display_mode({target:?}) failed: {e}");
        std::process::exit(1);
    }
    println!("set:    {target:?}");

    match glasses.get_display_mode() {
        Ok(m) => println!("after:  {m:?}"),
        Err(e) => eprintln!("get_display_mode after failed: {e}"),
    }
}
