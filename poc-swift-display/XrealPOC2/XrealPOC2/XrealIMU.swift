import simd

enum XrealIMUError: Error {
    case alreadyInitialized
    case glassesNotFound
    case notInitialized
    case otherError(code: Int32)
}

enum XrealDisplayMode: Int32 {
    case mode2D = 0
    case modeSBS3D = 1
}

class XrealIMU {

    // AV-1 (audit C3): unexpected FFI codes on the 60 Hz poll path must
    // degrade to nil, never crash — on unplug the Rust reader thread can
    // die many frames before Swift teardown runs, and a yanked peripheral
    // taking down the app while it holds the display capture is the worst
    // failure mode. Dedup so a persistent bad code logs once, not at 60 Hz
    // (benign race if both poll threads hit it simultaneously — worst case
    // is a duplicate log line).
    private var lastLoggedOrientationRC: Int32 = 0
    private var lastLoggedAngularVelocityRC: Int32 = 0

    init() throws {
        let rc = xreal_init()
        switch rc {
        case 0: break
        case -1: throw XrealIMUError.alreadyInitialized
        case -2: throw XrealIMUError.glassesNotFound
        default: throw XrealIMUError.otherError(code: rc)
        }
    }

    nonisolated deinit {
        xreal_shutdown()
    }

    func latestQuaternion() -> simd_quatf? {
        var buf = [Float](repeating: 0, count: 4)
        let rc = xreal_get_orientation(&buf)
        guard rc == 0 else {
            if rc != -4, rc != lastLoggedOrientationRC {
                lastLoggedOrientationRC = rc
                Log.debug(.tracking, tag: "imu", "XrealIMU: xreal_get_orientation rc=\(rc) — returning nil")
            }
            return nil
        }
        // WXYZ scalar-first: buf[0]=W, buf[1]=X, buf[2]=Y, buf[3]=Z
        return simd_quatf(ix: buf[1], iy: buf[2], iz: buf[3], r: buf[0])
    }

    /// Issue an MCU command over HID to change the glasses' display mode.
    /// Returns immediately on the Rust side after blocking up to ~250 ms for
    /// the IMU thread to dispatch the command; the OLED resolution change
    /// itself can take 500–1500 ms more to appear to macOS.
    func setDisplayMode(_ mode: XrealDisplayMode) throws {
        let rc = xreal_set_display_mode(mode.rawValue)
        switch rc {
        case 0: break
        case -1: throw XrealIMUError.notInitialized
        default: throw XrealIMUError.otherError(code: rc)
        }
    }

    func latestAngularVelocity() -> SIMD3<Float>? {
        var buf = [Float](repeating: 0, count: 3)
        let rc = xreal_get_angular_velocity(&buf)
        guard rc == 0 else {
            if rc != -4, rc != lastLoggedAngularVelocityRC {
                lastLoggedAngularVelocityRC = rc
                Log.debug(.tracking, tag: "imu", "XrealIMU: xreal_get_angular_velocity rc=\(rc) — returning nil")
            }
            return nil
        }
        return SIMD3<Float>(buf[0], buf[1], buf[2])
    }
}
