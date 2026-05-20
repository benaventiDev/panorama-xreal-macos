use hidapi::HidApi;

fn main() {
    let api = match HidApi::new() {
        Ok(a) => a,
        Err(e) => {
            eprintln!("HidApi init failed: {e}");
            std::process::exit(1);
        }
    };

    let mut xreal_hits = 0usize;
    let mut total = 0usize;

    println!("{:>6} {:>6} {:>4} {:>4} {:>4}  {}", "VID", "PID", "IF", "UP", "U", "PRODUCT");
    for d in api.device_list() {
        total += 1;
        let is_xreal = d.vendor_id() == 0x3318;
        if is_xreal {
            xreal_hits += 1;
        }
        let mark = if is_xreal { ">>" } else { "  " };
        println!(
            "{mark}0x{vid:04x} 0x{pid:04x} {iface:>4} 0x{up:02x} 0x{u:02x}  {prod} (manuf: {manu}, serial: {ser})",
            vid = d.vendor_id(),
            pid = d.product_id(),
            iface = d.interface_number(),
            up = d.usage_page(),
            u = d.usage(),
            prod = d.product_string().unwrap_or("?"),
            manu = d.manufacturer_string().unwrap_or("?"),
            ser = d.serial_number().unwrap_or("?"),
        );
    }
    println!();
    println!("Total HID devices visible to hidapi: {total}");
    println!("XREAL (VID 0x3318) interfaces visible: {xreal_hits}");
}
