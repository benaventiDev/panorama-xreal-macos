# Panorama

**A macOS menu-bar app that turns XREAL Air-class AR glasses into a head-tracked, multi-monitor virtual workspace.**

The glasses are treated less as an external monitor and more as a viewport into a much larger desk: Panorama creates large virtual displays (up to 5120×1440 and beyond), streams them into a stereo 3D scene, and keeps them world-locked as you turn your head, so you look around the workspace instead of dragging windows to it.

The project started because the vendor's macOS app (Nebula for Mac, now deprecated) forced mirrored output, forced a horizontal monitor layout, and had a shaky image.

> **Status: personal beta.** The app runs daily on the author's machines (macOS 26, Apple Silicon, XREAL Air 2 Pro). It is not notarized, has only been tested on one glasses model, and still uses some private macOS APIs. See [Status](#status).

---

## Features

- **3DoF head tracking**: the glasses' IMU is read over USB HID at about 1000 Hz and fused into an orientation quaternion (Madgwick-style AHRS with gyro-bias estimation). The magnetometer is off because it was the cause of yaw drift. Measured drift: 0.15°–0.39° over 5 minutes.
- **Motion prediction**: about 20 ms axis-angle look-ahead to hide sensor-to-photon latency.
- **World-locked virtual monitors**: up to 3 monitors placed on a "wall" in 3D space, rendered side-by-side in stereo (3840×1080 SBS) with Metal.
- **Private virtual displays**: each monitor is a real macOS display (via `CGVirtualDisplay`) that apps can use normally, captured live with ScreenCaptureKit through zero-copy IOSurface textures, with HiDPI up to 10240×2880 backing.
- **Glasses hidden from macOS**: the glasses hardware-mirror an internal compositor display, so they drop out of the display list, Mission Control and the cursor's travel space.
- **Per-monitor controls**: position, size, distance/depth, fine roll, 90° portrait, curvature, resolution, and capture source (its own virtual display, or mirroring a real display).
- **Recentering**: whole-wall or per-monitor recenter, gravity-level wall, yaw-only or full billboard mode.
- **Gaze zoom ("magnifier")**: hold a hotkey to magnify what you are looking at.
- **Arrangement memory**: the AR layout (`arrangement.json`), saved layout slots, and the macOS-side desktop arrangement are restored per display identity.
- **Display-config guardian**: repairs macOS display "scrambles" (unwanted mirroring, wrong mode, 50/60 Hz reverts) and restores the original config when the app quits.
- **Clamshell support**: if every real display goes away, a virtual monitor is promoted to main display.
- **UI**: menu-bar app, a SwiftUI settings window with 4 tabs, a first-run permission wizard (Screen Recording + Accessibility), Move Mode (drag/arrows), an identify-monitors overlay, and global hotkeys through a single `CGEventTap`.
- **Auto setup**: on connect, side-by-side (SBS) mode is switched on over HID and AR starts in about 2 seconds.
- **Diagnostics**: leveled and categorized logging with a runtime verbosity toggle, plus optional system-log, ioreg and pmset capture for hardware bug hunts.

### Global hotkeys (⌘⌥ + key)

| Keys | Action |
|---|---|
| `1` / `2` / `3` | Select monitor |
| `=` / `-` | Resize selected monitor |
| arrows (`⇧` = coarse) | Nudge on the wall |
| `,` / `.` | Closer / farther |
| `[` / `]` | Fine roll |
| `R` | Recenter |
| `B` | Toggle billboard mode |
| `M` | Move Mode |
| `I` | Identify monitors |
| `Z` (hold) / `X` | Gaze zoom / reset zoom |

---

## Architecture

```
┌────────────────────── Panorama.app (Swift) ───────────────────────┐
│ MenuBarController / SettingsView (SwiftUI) / FirstRunView         │
│                │          AppCommands (single command layer)      │
│ EventTapController ──────────┘   (hotkeys + cursor confinement)   │
│                                                                   │
│ AppDelegate: display orchestration                                │
│   CGVirtualDisplay (content monitors + compositor)                │
│   CGConfigureDisplayMirrorOfDisplay (glasses mirror compositor)   │
│   guardian, arrangement memory, clamshell, sleep/wake             │
│                                                                   │
│ ScreenCapture (SCStream → IOSurface → MTLTexture, zero-copy)      │
│ Renderer (Metal, stereo SBS, prediction, billboard, curve, zoom)  │
│ XrealIMU (Swift wrapper over C FFI)                               │
└───────────────────────────────┬───────────────────────────────────┘
                                │ C ABI (libxreal_imu.dylib)
┌───────────────────────────────┴───────────────────────────────────┐
│ poc-rust-drivers (Rust)                                           │
│   lib.rs   xreal_init / get_orientation / get_angular_velocity /  │
│            get_pose / set_display_mode / shutdown                 │
│   runner.rs  dedicated reader thread + command channel            │
│   fusion.rs  fusion-ahrs + frame/unit conversion (NED)            │
│   vendor/ar-drivers  patched ar-drivers-rs (USB HID protocol)     │
└───────────────────────────────────────────────────────────────────┘
```

| Layer | Stack |
|---|---|
| Driver + sensor fusion | Rust 2024, `hidapi`, `ar-drivers-rs` (vendored, PID patch), `fusion-ahrs`, `nalgebra` |
| Interop | `cdylib` + hand-written C header (`include/xreal_imu.h`), Swift bridging header |
| App | Swift, AppKit, SwiftUI, Metal / MetalKit, ScreenCaptureKit, CoreGraphics display APIs, IOKit power assertions, `CGEventTap` |
| Build | Xcode 26 (Run Script phase builds the Rust dylib with Cargo), ad-hoc codesign, `hdiutil` DMG |

### Repository layout

| Path | Contents |
|---|---|
| `poc-swift-display/XrealPOC2/` | The Panorama app (Xcode target is still named `XrealPOC2` internally), plus per-phase engineering notes (`*_NOTES.md`) |
| `poc-swift-display/XrealPOC2/poc4i-probes/` | Stand-alone CLI used to probe virtual-display and mirroring behavior |
| `poc-rust-drivers/` | Rust IMU driver, fusion and the C FFI library, plus test binaries in `src/bin/` |
| `planning/` | Design doc, POC plan and UI design reference |
| `docs/dev-notes/` | Session prompts, handoffs and the code audit from the AI-assisted workflow (see below) |

---

## Building

Requirements: **macOS 26+ on Apple Silicon**, Xcode 26, a Rust toolchain (`rustup`, edition 2024), and XREAL Air-class glasses (developed against an **Air 2 Pro**, USB PID `0x0432`).

```sh
# 1. Rust library (Xcode also runs this automatically as a build phase)
cd poc-rust-drivers
cargo build --release          # -> target/release/libxreal_imu.dylib
cargo run --bin enumerate      # optional: check the glasses are visible over HID

# 2. App
cd ../poc-swift-display/XrealPOC2
open XrealPOC2.xcodeproj       # set your own signing team, then Run
# or headless:
xcodebuild -project XrealPOC2.xcodeproj -scheme XrealPOC2 -configuration Release \
  -derivedDataPath /tmp/PanoramaRelease CODE_SIGNING_ALLOWED=NO clean build
```

For personal use, ad-hoc sign and package the app:

```sh
APP=/tmp/PanoramaRelease/Build/Products/Release/Panorama.app
codesign --force -s - "$APP/Contents/Frameworks/libxreal_imu.dylib"
codesign --force -s - "$APP"
STAGE=$(mktemp -d); ditto "$APP" "$STAGE/Panorama.app"; ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Panorama" -srcfolder "$STAGE" -ov -format UDZO dist/Panorama.dmg
```

First run: right-click the app, choose **Open**, then grant **Screen Recording** and **Accessibility** in the wizard. Put the glasses in their normal extended-display mode (in System Settings → Displays, set "Use as: Extended Display" once per display) and connect them. The app is unsandboxed because it needs raw USB HID access. Quit the vendor's app first, because the HID interface can only be claimed by one process.

---

## Status

**Works (wear-tested by the author):** head tracking, prediction, stereo rendering, virtual displays with mirror-hiding, 3 monitors, arrangement memory, menu-bar and settings UI, first-run wizard, roll/portrait/curve/distance, gaze zoom, clamshell, live resolution change, ad-hoc DMG packaging.

**Experimental / known gaps:**
- Only tested on XREAL Air 2 Pro and macOS 26.x. It depends on private `CGVirtualDisplay` APIs that may break in a future macOS update.
- An SBS flicker on one MacBook Air (glasses dropped by WindowServer shortly after SBS engages) was under investigation in late 2026. This is what the `Diagnostics.swift` instrumentation is for.
- Not notarized (no paid Developer ID). Distribution is ad-hoc for personal use.
- Lean parallax / pseudo-6DoF from accelerometer integration was researched and retired: IMU-only position drifts too much. Gaze zoom replaced it.
- Some regression-ledger items and a 4th monitor are still open (see `planning/xreal-mac-app-pocs.md`).

## How it was built

Development was AI-assisted with a structured multi-session workflow. A planning session wrote one scoped prompt per proof-of-concept (POC) or beta phase (`docs/dev-notes/*_PROMPT.md`). Implementation sessions built each phase on a feature branch and wrote a notes file with measurements and wear-test results. The author ran the physical wear-tests and approved every merge. The phases ran POC 1–4 (driver → fusion → stereo → world-lock → capture → virtual displays → integration), then 4J (product/UI), then Beta 5.x.

## Credits

- [`ar-drivers-rs`](https://github.com/badicsalex/ar-drivers-rs) by Alex Badics (MIT). It is vendored in `poc-rust-drivers/vendor/ar-drivers` with a local product-ID patch.
- [`fusion-ahrs`](https://crates.io/crates/fusion-ahrs), a Rust port of x-io Technologies' Fusion AHRS.
- The virtual-display approach follows public open-source work around the private `CGVirtualDisplay` API (for example, BetterDummy).

## Disclaimer

This is an independent hobby project. It is **not affiliated with, endorsed by, or supported by XREAL**. "XREAL", "Air" and "Nebula" are trademarks of their respective owners. This repository contains no vendor firmware, binaries or proprietary code. Use at your own risk: it changes your display configuration and talks to the glasses over USB.

## License

[MIT](LICENSE). Vendored third-party code keeps its own license.
