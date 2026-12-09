# Beta 5.2y — Gaze Zoom ("magnifier") — Fresh-Start Prompt
## Prompt for a NEW Claude Code session — MODEL: your choice (Opus or Fable)
## This REPLACES the abandoned lean-parallax experiment. Start clean off `main`.

Paste this whole file into a fresh session. This is a self-contained,
drift-free feature that sidesteps every problem that killed lean parallax.

Project root: <repo-root>/
Swift app: poc-swift-display/XrealPOC2 (Xcode). Rust driver: poc-rust-drivers.

---

## 0. Background you MUST read first

The lean-parallax experiment (Beta 5.2x) is DEAD — a documented physics
wall. Read `poc-swift-display/XrealPOC2/XrealPOC2/BETA52XR_RESEARCH_REPORT.md`
for the verdict: double-integrating accelerometer to get head POSITION is
infeasible on this hardware (½·b·t² drift, no mid-lean ZUPT possible, nobody
ships it). Do NOT revive it. This feature does something completely
different and safe: **user-driven zoom that uses ONLY the drift-free
orientation** — no integration, no drift, no swim.

### Git starting point (do this first)
1. Swift: branch fresh off **`main`** (NOT off `beta-5.2x-lean-parallax` —
   that branch is abandoned; leave it unmerged as a record, or delete it).
   `main` is clean. Name the new branch `beta-5.2y-gaze-zoom`.
2. Rust: the `beta-5.2x-pose-ffi` branch (xreal_get_pose atomic getter +
   m/s²→g unit fix + body-frame doc correction + passing cargo tests) is a
   KEEPER independent of lean — merge it to `master` with user approval, or
   confirm it's already merged. This feature only needs ORIENTATION, which
   that branch leaves byte-identical, so it's safe either way.
3. IMPORTANT — the old rotating-screen behaviour the user saw is stale
   UserDefaults from the lean rounds (`leanParallaxEnabled`, `leanDebugRoll`,
   `leanTuningV4`, etc.). Starting off `main` means none of that code exists,
   so nothing reads those keys — the rotating screen is gone by construction.

---

## 1. The feature (user's words, refined over a long session)

"Like a magnifier glass: I look directly at a part of the screen, engage an
analog control, and that monitor comes CLOSER. It should grow at a REGULAR
SPEED. A soft press brings it a little closer; the longer/harder I engage,
the closer it gets — still at that steady speed. When I RELEASE from a
partial zoom, it goes back to how it was ON ITS OWN (no button to undo it).
When I FULLY push it (reach the max), it STOPS THERE / latches. I want it
easy — like a spring-loaded button."

### Precise behaviour
- **Target**: the monitor the head is pointing at, chosen from the
  drift-free orientation quaternion only (head-forward ray → nearest monitor
  within a ~60° cone). Captured once at the START of a zoom so it doesn't
  switch mid-gesture.
- **Grow**: while engaged, the target monitor dollies CLOSER at a CONSTANT
  rate (progress/sec), reaching max in ~1.5–2 s. "Regular speed", not a
  twitchy 1:1 map to finger distance.
- **Release (partial)**: springs back to neutral on its own at a constant
  rate (a bit faster than grow).
- **Latch (reached max)**: holds there; a reset key releases it.
- **Crisp**: "closer" = dolly the virtual monitor nearer (bigger angular
  size, same resolution) — NOT a magnified bitmap. Implement as a TRANSIENT
  render-time scale of the monitor's position about the eye
  (`effectivePos = worldPosition * k`, k = 1 − progress·(1 − minFactor),
  minFactor ≈ 0.45). Scaling position about the eye keeps whatever you look
  at centred as it grows. NEVER mutate/save `worldPosition` — the zoom is
  transient; releasing restores the layout exactly.

---

## 2. Implementation notes (from the working prototype — reuse the wins)

A working version was built on the abandoned branch; here is its distilled
design so you rebuild it clean, plus the exact pitfalls hit.

### Renderer (Renderer.swift, in `draw(in:)`)
- Head-forward in world = `headRotation * SIMD4(0,0,-1,0)` (headRotation is
  the `float4x4(renderRot)` already computed each frame). Pick the monitor
  maximising `dot(fwd, normalize(worldPosition))`, gated at dot > 0.5.
- State machine per frame: resolve `engaged`; ramp `progress` up at a
  constant rate while engaged (latch at 1.0), else spring down to 0. dt
  clamped to ≤0.05 s.
- Apply `effectivePos = m.worldPosition * zoomDepthFactor(index)` ONLY for
  the target monitor when building its model matrix (and its facePitch);
  1.0 for all others. Don't touch the stored position.

### Input (EventTapController.swift — the tricky part)
- The app already has a CGEventTap (Accessibility-granted, main run loop)
  for hotkeys + Move Mode. Add input here.
- **Trackpad pinch is the user's chosen input but capture is BEST-EFFORT**:
  NSEventTypeMagnify has no named CGEventType (raw value 30). You can add
  `(1 << 30)` to the mask and read `NSEvent(cgEvent: event)?.magnification`,
  observe-only (never swallow). In the prototype this compiled and ran but
  it was UNVERIFIED whether magnify events actually flow through the session
  tap — TEST THIS FIRST with logging. If pinch doesn't fire, fall back to
  one of: (a) two-finger SCROLL gesture (scrollWheel IS reliably tapped —
  momentum scroll up = engage), (b) Force Touch pressure via an NSView/
  pressure events if the AR window can receive them, (c) keep the key-hold
  as primary. Decide with the user based on what the log shows.
- **Guaranteed fallback that DOES work**: hold **⌘⌥Z** = engage (auto-repeat
  keyDowns re-assert "held"; keyUp releases — add keyUp to the tap mask).
  Ship this regardless so the mechanic is always testable.
- **Reset/unlatch**: **⌘⌥X**.
- Log every input event (`poc4jLog("zoom", …)`) so which channel fires is
  visible in /tmp/XrealPOC2.log.

### HARD-WON PITFALLS (do not repeat)
- **NEVER assign ⌘⌥8, ⌘⌥=, or ⌘⌥−** to anything: these are macOS
  Accessibility Zoom shortcuts (system-level screen zoom). They cost the
  lean session two debugging rounds masquerading as an app bug. ⌘⌥Z/⌘⌥X are
  clear.
- The app persists lots in UserDefaults; a stale key silently re-applying
  old behaviour bit us repeatedly. This feature should keep NO persisted
  state (it's transient and user-driven) — that sidesteps the whole class.
- Verify with the glasses actually on; the user is the instrument.

---

## 3. Wear-test protocol

1. Look at a monitor, hold ⌘⌥Z → it eases closer at a steady speed; release
   → springs back on its own. (Guaranteed path — must work.)
2. Hold ⌘⌥Z to the max → latches ("Zoom locked" toast); ⌘⌥X → releases.
3. Try trackpad pinch-open → does it engage? Check the [zoom] log for
   magnify events. If yes, pinch is the shipping input; if no, pick a
   fallback with the user.
4. Confirm: releasing always restores the exact layout (nothing saved);
   looking at a different monitor targets that one; head rotation while
   zoomed doesn't make it swim (it's orientation-locked, so the zoomed
   monitor stays put in the world).

## 4. Wrap-up
- BETA52Y_NOTES.md: final input decision, constants, wear-test results +
  user quotes, verdict (KEEP default-on / KEEP-behind-toggle / iterate).
- Off-by-default is NOT required (it's user-triggered and harmless), but a
  menu/Settings mention is nice.
- Merge to `main` only what the verdict justifies, with user approval.
- The Rust `beta-5.2x-pose-ffi` branch merges independently (keeper).
