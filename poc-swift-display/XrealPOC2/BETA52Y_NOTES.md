# Beta 5.2y — Gaze Zoom ("magnifier") — Notes

**Date:** 2026-07-21 · Branch: `beta-5.2y-gaze-zoom` (off `main`) · Status: **built, wear-tested, working**

## What it is

A user-driven, drift-free zoom: look at a monitor, engage an analog control, and that
monitor dollies **closer**. Uses ONLY the orientation quaternion (to pick the target) plus
the user's own input (for the amount) — no accelerometer integration, so it cannot swim /
glide / drift (the failure modes that killed lean parallax, Beta 5.2x). The zoom is a
**transient render-time dolly** (`worldPosition * k` about the eye); `worldPosition` is never
mutated, so releasing restores the exact layout — a magnifier, not a re-layout.

## Final behaviour (after wear-test iteration)

**Analog (default) — "grow & hold anywhere":** hold to grow at a steady rate; **release and it
freezes right there and holds** (stop at whatever zoom you like); hold again to grow more from
that point; **⌘⌥X** springs it back to normal. This replaced the original spec (partial springs
back, max latches) at the user's request — "if you can't rest at an intermediate point, why have
a smooth transition." The two Fixed feels keep the original spring-back-on-release character.

Three feels, selectable in **Settings → Tracking → Gaze Zoom** (persisted key `gazeZoomMode`,
default `analog`):
- **Analog** — grow & hold anywhere (above).
- **Fixed — hold to view** — eases to one fixed level while held; release → springs back.
- **Fixed — press to toggle** — a press latches the fixed level hands-free; press again / ⌘⌥X → back.

The zoom's live state (progress/target) is fully transient; only the *feel* preference persists.

## Inputs (verdict)

- **⌥ + trackpad pinch-open** — the primary control. **Verdict: the CGEventTap raw-magnify
  approach (type 30) does NOT work** — magnify is an `NSEvent` *gesture*, not a low-level
  `CGEvent`, so the session tap never sees it. **Fix that works:** `NSEvent.addGlobalMonitorFor
  Events(matching: .magnify)` (+ a local monitor) in `AppDelegate`. Monitors are **observe-only**
  (cannot consume the event), so other apps' pinch-to-zoom is never blocked.
- **The ⌥ gate:** pinch is forwarded to gaze zoom **only while ⌥ Option is held**
  (`event.modifierFlags.contains(.option)`). Plain pinches are ignored by us and stay owned by
  whatever app is focused → **zero interference** with system pinch-to-zoom.
- **⌘⌥Z (hold)** — guaranteed keyboard fallback (grow while held). Auto-repeat keyDowns are
  handled on the rising edge only (early bug: they were re-firing every frame).
- **⌘⌥X** — reset / spring back to normal.
- Avoided the macOS Accessibility-Zoom traps (⌘⌥8 / ⌘⌥= / ⌘⌥−). ⌘⌥Z / ⌘⌥X (keyCodes 6 / 7) are free.

## Key constants (Renderer.swift)

`zoomRampPerSec = 0.6` (≈1.7 s to full) · `zoomSpringPerSec = 1.4` · `zoomMinDepthFactor = 0.45`
(full zoom ≈ 2.2× nearer) · `zoomFixedLevel = 1.0` · gaze cone `dot > 0.5` (~60°) · dt clamp ≤ 0.05 s.

## Files touched

`Renderer.swift` (state machine, gaze pick, `updateZoom`, `zoomDepthFactor`, draw-loop `effPos`),
`EventTapController.swift` (⌘⌥Z hold + keyUp, ⌘⌥X `resetZoom` hotkey; the raw-magnify tap is
inert — kept harmless), `AppDelegate.swift` (pinch NSEvent monitors + ⌥ gate, hotkey wiring,
persisted `gazeZoomMode`, snapshot), `AppCommands.swift` / `SettingsModel.swift` / `SettingsView.swift`
(the mode picker), `project.pbxproj` (dylib signing — see below).

## Signing crash (caused and permanently fixed this session)

Rebuilding the Rust `libxreal_imu.dylib` made it **ad-hoc signed (no Team ID)** while the app is
signed with team `<TEAM_ID>`. Under hardened runtime, macOS library validation rejects the
mismatch → **dyld `__abort_with_payload` / SIGABRT at launch** (before any Swift runs). Root cause:
the "Build Rust dylib" xcodeproj phase only ran `cargo build` and never signed the output.

**Permanent fix:** that phase now re-signs the dylib with the app's identity on every build:
```
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY}" ] && [ "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]; then
  codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY}" "target/release/libxreal_imu.dylib"
fi
```
So its Team ID always matches the app. Lesson: any embedded non-platform dylib must carry the
app's Team ID (or the app needs `com.apple.security.cs.disable-library-validation`).

## Verdict

**KEEP** — behind the Settings picker, default Analog. Wear-tested working end-to-end: ⌘⌥Z and
⌥+pinch both drive it, hold-anywhere holds cleanly, ⌘⌥X resets, layout always restored, no
interference with other apps' pinch. User: *"perfect it worked."*

## Not done (deliberately)

- **Merge to `main`** — pending explicit approval.
- **Default-feel A/B** — user is happy with Analog; the two Fixed feels weren't formally compared.
- Rust `beta-5.2x-pose-ffi` branch merges independently (keeper; this feature only needs orientation).
