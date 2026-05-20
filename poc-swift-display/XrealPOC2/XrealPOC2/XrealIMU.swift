import simd

enum XrealIMUError: Error {
    case alreadyInitialized
    case glassesNotFound
    case otherError(code: Int32)
}

class XrealIMU {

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
        if rc == -4 { return nil }
        guard rc == 0 else {
            fatalError("xreal_get_orientation failed with rc=\(rc)")
        }
        // WXYZ scalar-first: buf[0]=W, buf[1]=X, buf[2]=Y, buf[3]=Z
        return simd_quatf(ix: buf[1], iy: buf[2], iz: buf[3], r: buf[0])
    }

    func latestAngularVelocity() -> SIMD3<Float>? {
        var buf = [Float](repeating: 0, count: 3)
        let rc = xreal_get_angular_velocity(&buf)
        if rc == -4 { return nil }
        guard rc == 0 else {
            fatalError("xreal_get_angular_velocity failed with rc=\(rc)")
        }
        return SIMD3<Float>(buf[0], buf[1], buf[2])
    }
}
