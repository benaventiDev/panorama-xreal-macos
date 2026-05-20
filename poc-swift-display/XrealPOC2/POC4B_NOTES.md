# POC 4B — Live ScreenCaptureKit Capture

Swap POC 4A's static `test-image.png` for a live ScreenCaptureKit
stream of the main macOS display, rendered on the same world-locked
16:9 quad. Everything else — quaternion math, arrow-key positioning,
stability-based reference capture, the quad geometry — preserved
exactly from POC 4A.

## Setup

- Xcode project: `XrealPOC2.xcodeproj` (unchanged target settings).
- macOS: latest available, with Screen Recording TCC permission
  granted to `XrealPOC2`.
- App sandbox: disabled (`ENABLE_APP_SANDBOX = NO`). Hardened runtime
  enabled. No entitlement changes needed for ScreenCaptureKit on this
  config — TCC handles authorization at runtime.
- No Info.plist key required for Screen Recording (unlike camera /
  microphone). macOS prompts on first call to `SCShareableContent`.
- Rust pipeline (`libxreal_imu.dylib`, `MagMode::Off`) unchanged.

## Permission flow

- First launch on a fresh project: macOS popped the Screen Recording
  permission dialog automatically the first time `SCShareableContent.excludingDesktopWindows`
  was called.
- Granting required toggling `XrealPOC2` on in
  System Settings → Privacy & Security → Screen Recording.
- After granting, relaunch was required for the permission to take
  effect (typical macOS TCC behavior — the OS asks the app to be
  restarted before it sees the new grant).
- Subsequent launches: no prompt, capture starts immediately.

## Code changes

### New file: `XrealPOC2/ScreenCapture.swift`

Single class `ScreenCapture: NSObject, SCStreamDelegate, SCStreamOutput`.

- `init(device:)` creates a `CVMetalTextureCache` bound to the
  renderer's `MTLDevice`.
- `start() async throws`:
  - `SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)`
  - Picks the display whose `displayID == CGMainDisplayID()` (the
    laptop's built-in display), with `content.displays.first` as a
    fallback for unusual configs.
  - Filters out our own bundle from the capture via
    `SCContentFilter(display:excludingApplications:exceptingWindows:)`.
    Belt-and-suspenders since our window already lives on the
    separate 3840×1080 glasses display.
  - `SCStreamConfiguration`: native display resolution,
    `kCVPixelFormatType_32BGRA`, 60 fps cap
    (`CMTime(value: 1, timescale: 60)`), `queueDepth = 5`,
    `showsCursor = true`, `capturesAudio = false`.
  - Adds itself as a `.screen` stream output on a
    `.global(qos: .userInteractive)` queue.
- `stream(_:didOutputSampleBuffer:of:)`:
  - Reads the `SCStreamFrameInfo.status` attachment; bails on
    anything other than `.complete` so we don't try to texturize
    idle/blank frames.
  - Pulls the `CVPixelBuffer`.
  - `CVMetalTextureCacheCreateTextureFromImage(..., .bgra8Unorm_srgb, ...)`
    — IOSurface-backed, zero CPU copy.
  - Atomically swaps the latest `(CVMetalTexture, MTLTexture)`
    behind an `NSLock`. Both are retained because the MTLTexture's
    IOSurface backing is tied to the CVMetalTexture's lifetime —
    dropping the wrapper would let the GPU read freed memory.
  - Heartbeat log every 60 frames (~1 Hz) for visibility.
- `stream(_:didStopWithError:)`: logs the failure reason for
  diagnostics.

### `Renderer.swift`

- Added `var screenCapture: ScreenCapture?` property. Set by
  `AppDelegate` after the renderer is constructed.
- In `draw(in:)`, the fragment texture is chosen per-frame:
  `screenCapture?.latestTexture() ?? texture`. The POC 4A static
  `texture` remains and serves as a fallback during the warmup
  window before the first capture frame arrives or if Screen
  Recording permission is denied.
- No other changes — pipeline state, sampler, buffers, quad
  geometry, view/projection math, IPD handling, recenter logic all
  identical to POC 4A.

### `AppDelegate.swift`

- New private property `screenCapture: ScreenCapture?`.
- New `startScreenCapture(renderer:)` method called from
  `applicationDidFinishLaunching` right after `renderer.imu = imu`.
- Builds a `ScreenCapture` against `renderer.device`, hands it back
  to the renderer, then kicks off `capture.start()` inside a `Task`
  so the launch path doesn't stall on the TCC prompt.
- Any thrown error (permission denied, etc.) is caught and logged;
  the app stays alive and the renderer falls back to the static
  test image. No crashes on denial.

### Project file (`project.pbxproj`)

- A first-pass write of `ScreenCapture.swift` landed at the project
  root by mistake, leaving four stale references in `pbxproj` that
  pointed to the now-moved file. After moving the file inside
  `XrealPOC2/XrealPOC2/` (where the synchronized file group picks
  it up automatically), the four stale entries were removed by hand
  (PBXBuildFile, PBXFileReference, the root PBXGroup child entry,
  and the PBXSourcesBuildPhase entry). Final state: only the
  synchronized group contributes the file. Build succeeded.

### Not touched (per POC plan)

- Quaternion math, NED → Metal conjugation, motion-prediction at
  20 ms, stability-based reference capture — unchanged.
- 0.8 m × 0.45 m 16:9 quad geometry, UV mapping — unchanged.
- Arrow-key handlers in `GameViewController.swift`, IPD adjust,
  recenter, escape — unchanged.
- Shaders (`Shaders.metal`), `ShaderTypes.h` — unchanged.
- Rust pipeline, `XrealIMU.swift` — unchanged.

## ScreenCaptureKit configuration used

| Parameter | Value | Notes |
|---|---|---|
| Display | `CGMainDisplayID()` | The laptop's built-in display. |
| Resolution | Native display W×H | `mainDisplay.width` / `.height`. |
| Pixel format | `kCVPixelFormatType_32BGRA` | Matches Metal `.bgra8Unorm_srgb` directly. |
| Metal pixel format | `.bgra8Unorm_srgb` | Same as `MTKView.colorPixelFormat`; sRGB decode happens in the sampler. |
| Frame rate cap | 60 fps (`CMTime(1, 60)`) | Matches MTKView's typical refresh. |
| Queue depth | 5 | Default. No back-pressure issues observed. |
| Cursor | shown | `config.showsCursor = true`. |
| Audio | off | `config.capturesAudio = false`. |
| Excluded apps | Self (by bundle ID) | Anti-recursion belt-and-suspenders. |

## Test results

### Step 1 — permission flow

- macOS prompted for Screen Recording on first launch. Permission
  granted via System Settings. App was relaunched.
- User report: "yes [the permission prompt] appeared" (initially
  expected differently but ultimately worked first-try after grant).

### Step 2 — capture starts and emits frames

- After grant + relaunch, the app launched cleanly. Live capture
  was visible immediately when the user looked at the rendered
  output.
- User: "It worked I guess I see in our gray application I see my
  main monitor." (This was the laptop-display window prior to
  putting the glasses on — confirms end-to-end pipeline.)

### Step 3 — wear glasses, world-lock + live content

- Live capture visible in the floating rectangle in the glasses.
- World-lock held cleanly with live content — identical behavior
  to POC 4A's static image.
- User: "yes it shows the main screen and yes its locked in space".

### Step 4 — arrow keys and depth

- Arrow keys moved the quad as in POC 4A.
- User initially noted the default 0.8 × 0.45 m @ 2 m felt "too
  small" — the rectangle filled roughly half the FOV centered,
  which was acceptable in POC 4A with the dense terminal-mockup
  test image but felt undersized once the source became a real
  laptop screen at real OS scaling.
- User pressed `.` (closer) 3–4 times → quad at approximately
  z = −1.7 to −1.6 m. At that distance the quad effectively fills
  the visible FOV and the laptop screen content becomes
  comfortable to look at.
- User: "I was able to make it fill the screeen with the . and its
  good now I press the . like 3 or 4 times".
- Final user-chosen position: roughly **z ≈ −1.6 m**,
  x = 0, y = 0 (default lateral/vertical, only depth adjusted).

### Step 5 — interactive use

- Mouse movement on the laptop is visible in the floating
  rectangle.
- Keyboard input on the laptop produces visible changes in the
  rectangle.
- Rectangle stays world-locked while the user interacts with the
  laptop.
- User: "yes mouse is visialb eand input as well and the rectangle
  works while I interact with it".

## Performance

- Capture stream ran without console errors. No `didStopWithError`
  callbacks observed.
- IOSurface-backed zero-copy texture path means no per-frame CPU
  blits. GPU samples directly from the same memory ScreenCaptureKit
  wrote into.
- No reports of judder, frame drops, or visible tearing during
  interactive use.
- Latency reported as acceptable for typing and mouse interaction
  — no specific number captured, but subjectively responsive
  enough that the user did not flag it.

## Outcome

**Outcome A** — live capture works cleanly, world-lock holds with
live content under interaction, mouse + keyboard reflected in the
floating rectangle, default-then-adjusted position usable. POC 4B
is done. The texture pipeline now consumes a live screen source
and the full capture → render → world-lock loop is validated.

## Recommendations for POC 4C (virtual display upgrade)

Things observed in 4B that will affect 4C:

1. **Initial sizing.** The default 0.8 × 0.45 m @ 2 m felt right
   for the dense synthetic test image (POC 4A) but feels small
   for a real laptop UI at the OS's actual rendering scale. The
   user converged on ~1.6 m via the `.` key. Consider:
   - Changing the default `quadWorldPosition.z` from −2.0 to
     somewhere in the −1.4 to −1.7 m range so the comfortable
     position is the default.
   - Or making the quad geometry larger (e.g., 1.0 × 0.5625 m)
     and keeping z = −2.0.
   - This is a UX defaults question, not a technical one — POC
     4C should pick a default that suits a "virtual monitor"
     reading distance.

2. **Display selection.** POC 4B captures `CGMainDisplayID()`. For
   4C, the virtual display created by BetterDisplay (or similar)
   will show up as another entry in `content.displays`. The
   selection logic needs to change:
   - Either pick the display by name / description (BetterDisplay
     names its virtual displays distinctly).
   - Or pick the display whose `displayID` is not equal to
     `CGMainDisplayID()` and is not equal to the 3840×1080 glasses
     display.
   - Or expose a key binding to cycle through `content.displays`
     and let the user pick.

3. **Resolution and aspect.** A BetterDisplay virtual display can
   be configured at arbitrary resolutions. The 16:9 quad assumes
   1.778 aspect. If the virtual display is set up at a different
   aspect (e.g., 16:10 for a MBP-style virtual monitor), either:
   - Reshape the quad to match the source aspect at runtime
     (read `mainDisplay.width / mainDisplay.height` from
     ScreenCaptureKit and rebuild the position buffer once at
     start).
   - Or letterbox by adjusting UVs.
   - The shader and renderer don't care which approach we pick.

4. **Permission cost is paid.** The Screen Recording TCC grant
   from POC 4B carries over for the same bundle ID. POC 4C
   won't re-prompt as long as the bundle ID, signing identity,
   and binary path stay stable.

5. **`SCContentFilter(excludingApplications:)` is cheap insurance.**
   For 4C the virtual display is even less likely to ever show our
   app (since our app's window lives on the glasses display, not
   on the virtual display), but keeping the self-exclusion costs
   nothing and protects against debug runs on a single physical
   display.

6. **`config.queueDepth = 5` was enough.** No back-pressure issues
   under interactive load. No reason to change this for 4C.

7. **Fallback path is useful and should stay.** Keeping the POC 4A
   static image as a fallback when `latestTexture()` is nil meant
   the app always shows *something* even before capture warms up
   or if permission is denied. This is good UX and POC 4C should
   keep it.

8. **`SCStreamFrameInfo.status` check matters.** Idle/blank frames
   from ScreenCaptureKit (e.g., when the source display has no
   pixel changes for a while) come through the same callback. The
   status filter prevents needlessly recreating textures from
   stale buffers.
