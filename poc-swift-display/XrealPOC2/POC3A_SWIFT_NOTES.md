# POC 3A-Swift — FFI plumbing

## Setup
- **Xcode**: 26.4.1 (Build 17E202)
- **macOS**: 26.3.1 (Darwin 25.3.0)
- **Swift**: 6.2.4 (swiftlang-6.2.4.1.4)
- **Project state**: POC 2 complete — borderless 3840x1080 SBS window on glasses display, two static white quads fusing correctly at IPD offset 0.
- **Rust dylib**: `<repo-root>/poc-rust-drivers/target/release/libxreal_imu.dylib`

## Implementation

### Step 1: Build phase + linking

**Approach**: Modified `project.pbxproj` to add all build infrastructure while Xcode was closed (pbxproj cannot be safely edited while Xcode is running).

**Run Script build phase** ("Build Rust dylib") added as the first phase in the main target's build order, before Sources:

```bash
export PATH="$HOME/.cargo/bin:$PATH"
cd <repo-root>/poc-rust-drivers
cargo build --release
```

`alwaysOutOfDate = 1` set so the script runs every build (cargo's own incremental check makes this cheap when nothing changed).

**Linking**: `libxreal_imu.dylib` added as a PBXFileReference (absolute path to Rust target/release), included in the main target's PBXFrameworksBuildPhase.

**Embedding**: PBXCopyFilesBuildPhase ("Embed Libraries") added after Resources, with `dstSubfolderSpec = 10` (Frameworks directory) and `CodeSignOnCopy` attribute so the dylib is re-signed with the app's identity.

**Build settings changed** (target-level, both Debug and Release):
- `HEADER_SEARCH_PATHS = "<repo-root>/poc-rust-drivers/include"`
- `LIBRARY_SEARCH_PATHS = "<repo-root>/poc-rust-drivers/target/release"`
- `ENABLE_APP_SANDBOX = NO` (was YES — IOKit HID access for USB is blocked by App Sandbox)

**Build settings changed** (project-level, both Debug and Release):
- `ENABLE_USER_SCRIPT_SANDBOXING = NO` (was YES — the cargo build script needs filesystem access outside the build directory)

**Verification** (otool -L on the debug dylib, since Xcode 26 uses a thin stub binary + debug dylib):
```
@rpath/XrealPOC2.debug.dylib (compatibility version 0.0.0, current version 0.0.0)
@rpath/libxreal_imu.dylib (compatibility version 0.0.0, current version 0.0.0)
```

`libxreal_imu.dylib` confirmed present in `XrealPOC2.app/Contents/Frameworks/`.

### Step 2: Bridging header

**File**: `XrealPOC2/ShaderTypes.h` (already configured as the Objective-C Bridging Header via `SWIFT_OBJC_BRIDGING_HEADER = "$(TARGET_NAME)/ShaderTypes.h"`).

**Contents** (added `#import "xreal_imu.h"`):
```c
#ifndef ShaderTypes_h
#define ShaderTypes_h

#import "xreal_imu.h"

#endif /* ShaderTypes_h */
```

The `HEADER_SEARCH_PATHS` setting makes the Rust project's `include/` directory visible, so the bare `"xreal_imu.h"` import resolves correctly.

### Step 3: XrealIMU wrapper

**File**: `XrealPOC2/XrealIMU.swift`

```swift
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
```

Notes:
- `simd_quatf` initializer is `(ix:iy:iz:r:)` in Swift 6.2 / Xcode 26, not `(ix:iy:iz:real:)` as documented in older references. Caught by build error.
- `nonisolated deinit` required because the project uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, making classes `@MainActor` by default. `deinit` is always nonisolated in Swift 6.
- No axis remapping or sign correction applied — raw AHRS output passed through. POC 3B will handle camera-frame mapping.

### Step 4: Debug print

**Where**: `AppDelegate.swift` — `XrealIMU` instantiated in `applicationDidFinishLaunching`, held as a property for the app's lifetime.

**Polling**: `Timer.scheduledTimer` at 0.1s interval (~10 Hz). Uses target/selector pattern to avoid `@Sendable` closure issues with `@MainActor` isolation.

**Format**: `t=82.4s q=[+0.144, +0.418, +0.842, +0.309] ω=[+0.014, -0.092, +0.062]`

The rendering loop (Renderer, MTKView, draw calls) is completely untouched.

### Step 5: Verification

**Console output sample**:
```
t=82.4s q=[+0.144, +0.418, +0.842, +0.309] ω=[+0.014, -0.092, +0.062]
t=82.5s q=[+0.149, +0.423, +0.838, +0.312] ω=[-0.233, +0.037, -0.018]
t=82.6s q=[+0.154, +0.424, +0.833, +0.320] ω=[-0.153, +0.006, -0.055]
t=82.7s q=[+0.157, +0.424, +0.831, +0.323] ω=[-0.022, +0.045, -0.034]
t=82.8s q=[+0.158, +0.427, +0.830, +0.323] ω=[+0.022, +0.002, -0.011]
t=82.9s q=[+0.159, +0.430, +0.829, +0.322] ω=[+0.012, +0.032, -0.007]
t=83.0s q=[+0.159, +0.432, +0.827, +0.323] ω=[-0.020, +0.006, +0.012]
t=83.1s q=[+0.160, +0.436, +0.825, +0.322] ω=[-0.019, +0.017, -0.008]
t=83.2s q=[+0.162, +0.440, +0.822, +0.323] ω=[-0.040, -0.015, +0.018]
t=83.3s q=[+0.164, +0.443, +0.821, +0.323] ω=[-0.017, +0.011, -0.025]
t=83.4s q=[+0.165, +0.445, +0.819, +0.322] ω=[-0.009, -0.012, -0.005]
```

**User confirmation**: Confirmed. User rotated glasses through pitch, yaw, and roll for ~8 seconds. Quaternion components swung through full range (e.g. W: -0.72 to +0.55), angular velocity peaked at ~17 rad/s. All four quaternion components and all three angular velocity axes responded to physical rotation.

**SBS display**: Two white quads fuse correctly into one perceived quad when viewed with both eyes. POC 2 rendering unchanged.

## Surprises

1. **pbxproj cannot be edited while Xcode is open** — Xcode's file watcher crashes or corrupts state. Had to close Xcode, edit in a separate Claude Code terminal session, then reopen.

2. **`simd_quatf` initializer label changed** — Swift 6.2 / Xcode 26 uses `r:` instead of `real:` for the scalar component. Build caught this immediately.

3. **Xcode 26 debug builds use a stub binary** — `otool -L` on the main binary only shows `XrealPOC2.debug.dylib` and `libSystem`. The actual dylib linkage (including `@rpath/libxreal_imu.dylib`) is on the `.debug.dylib`, not the main executable. This is a new Xcode 26 behavior.

4. **`LIBRARY_SEARCH_PATHS` needed separately** — Adding the dylib as a PBXFileReference with an absolute path and including it in PBXFrameworksBuildPhase was not sufficient for the linker. Had to explicitly add `LIBRARY_SEARCH_PATHS` pointing to the Rust target/release directory.

5. **App Sandbox must be disabled** — The Rust dylib uses IOKit HID to access the glasses via USB. App Sandbox blocks IOKit HID access; the `com.apple.security.device.usb` entitlement exists but is only valid for Developer ID distribution, not development builds. Disabling the sandbox entirely was the simplest fix for a POC.

6. **User Script Sandboxing must be disabled** — Xcode 26 defaults `ENABLE_USER_SCRIPT_SANDBOXING = YES`, which prevents Run Script build phases from accessing paths outside the build directory. The cargo build script needs to access the Rust project directory, so this had to be set to NO at the project level.

## Open questions for POC 3B

- The quaternion values in the sample show gradual drift even with glasses stationary on a desk. Need to determine if this is real sensor drift (expected from consumer IMU) or an AHRS convergence artifact.
- Axis mapping from the AHRS body frame to the Metal camera frame is not yet characterized. POC 3B will need to empirically determine which quaternion component corresponds to pitch/yaw/roll relative to the renderer's coordinate system.
- Angular velocity signs and axes relative to the glasses' physical axes are undocumented ("opaque body-frame values" per the C header). POC 3B may need to characterize these empirically if they're used for prediction or damping.
