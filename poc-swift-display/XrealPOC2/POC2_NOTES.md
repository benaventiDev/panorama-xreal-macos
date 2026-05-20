# POC 2 — Stereo display on glasses

## Setup
- Mac: Apple Silicon (M-series), macOS 26.3.1 (Tahoe), Xcode 26.4.1
- Glasses: Xreal Air 2 Pro
- Cable: direct USB-C from Mac to glasses
- Mac model: Mac14,13

## Attempts / steps

### Step 1: Strip demo — DONE
- Removed: spinning cube mesh, Model I/O mesh builder, texture loader, uniform buffers, depth/stencil state, projection/rotation matrix math
- Removed: all helper functions (matrix4x4_rotation, matrix4x4_translation, matrix_perspective_right_hand, radians_from_degrees)
- Simplified ShaderTypes.h to empty bridging header (no shared types needed)
- Simplified Shaders.metal: pass-through vertex shader (float2 → float4) + constant white fragment shader
- Resulting state: builds clean, runs, shows dark gray window with no geometry

### Step 2: Display detection — DONE
- Enumeration approach: iterate `NSScreen.screens` in `AppDelegate.applicationDidFinishLaunching`
- Detection logic looks for 3840×1080 (SBS mode resolution)
- Prints each screen's localizedName, frame, and backingScaleFactor to stdout
- Fallback: if no 3840×1080 display found, uses main screen with a console message

### Step 3: Fullscreen on glasses — DONE
- Window setup: reuse the storyboard-created window, strip to `.borderless` style mask
- `window.setFrame(screen.frame, display: true)` positions it on the target display
- `window.hasShadow = false`, `backgroundColor = .black` for clean appearance
- Window level set to `.normal` (not `.screenSaver`) to keep Cmd+Tab accessible during development
- Escape key quits the app (since borderless window has no close button)
- Fallback: without glasses connected, runs on main screen for desk iteration
- macOS initially prompts "Mirror or Extended Display" — must choose Extended Display

### Step 4: Two quads — DONE
- NDC math: pixel coords converted via `ndcX = px / viewportWidth * 2 - 1`
- Left quad center: pixel (viewportWidth/4, viewportHeight/2) → NDC (-0.5, 0.0)
- Right quad center: pixel (3*viewportWidth/4, viewportHeight/2) → NDC (+0.5, 0.0)
- Quad size: 400×400 pixels (square in pixel space, rectangular in NDC due to aspect ratio)
- 12 vertices (6 per quad, two triangles each), uploaded as packed_float2 to buffer index 0
- No index buffer — simplest possible draw call
- Verified: two white squares visible on both main screen (fallback) and glasses display (extended)

### Step 5: IPD adjustment — DONE (code ready, not testable without SBS mode)
- Keyboard handler: `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` — local event monitor pattern
- Left arrow or `[`: shift quads inward by 2 px (Shift: 10 px)
- Right arrow or `]`: shift quads outward by 2 px (Shift: 10 px)
- Escape: quit app
- Command-modified keys pass through to menu bar (Cmd+Q works)
- Current IPD offset printed to stdout on each adjustment
- IPD offset splits evenly: left quad shifts left by offset/2, right quad shifts right by offset/2

### Step 6: IPD iteration — BLOCKED
- Cannot test: glasses are in 2D mode, both eyes see both squares
- SBS (3D) mode required for per-eye image routing

## Measurements
- Display resolution detected: 1920×1080 (2D mode — NOT 3840×1080 SBS mode)
- Refresh rate: TBD
- Backing scale factor: TBD (likely 1.0)
- Final IPD offset: N/A — blocked on SBS mode

## Key finding: SBS mode requires programmatic activation

The original plan assumed the glasses have a physical SBS/3D mode button. **They do not.**

### What we observed
- The Xreal Air 2 Pro has only brightness and contrast buttons — no SBS toggle
- In macOS extended display mode, the glasses report as 1920×1080 only
- No 3840×1080 resolution option is available in System Settings → Displays
- In 2D mode, both lenses show the same 1920×1080 image (normal binocular viewing)
- The two-quad rendering works correctly on the glasses in 2D mode, but both eyes see both quads — no stereo fusion possible

### What this means
- SBS 3D mode (where the display routes left half to left eye, right half to right eye) must be activated **programmatically** via USB HID commands to the glasses
- This is what Nebula (Xreal's app) does on Windows/Android
- Open-source projects have reverse-engineered the protocol (search: xreal USB HID, nreal firmware tools)
- Once SBS mode is active, the glasses should advertise 3840×1080, and our existing rendering code should work as-is

### Impact on POC plan
- The rendering pipeline (Steps 1–5) is complete and verified
- The blocker is purely on the **device control** side: we need to send a USB command to switch the glasses into SBS mode
- This was explicitly out of scope for POC 2 ("Don't try to programmatically toggle the glasses' SBS 3D mode")
- **Recommendation:** Add an intermediate step (POC 2.5?) to implement the USB HID command for SBS mode toggle, then return to this code for Step 6

## Conclusion (as of original session — partial; superseded by addendum below)
- Exit criterion met? **No** — stereo fusion not achievable without SBS mode
- Rendering pipeline: **fully functional**, verified on both main screen and glasses display
- Blocker: SBS mode activation requires USB HID commands to the glasses hardware
- All rendering code is ready to go once SBS mode is available — detection logic already looks for 3840×1080
- Open questions for planning session:
  1. Should POC 2.5 cover USB HID SBS mode toggle? Or fold it into POC 2?
  2. Research needed: exact USB HID command/protocol for Xreal Air 2 Pro SBS toggle
  3. Alternative: try BetterDisplay (third-party macOS app) to force 3840×1080 resolution — might auto-trigger SBS mode

---

## Addendum — final POC 2 result

**Exit criterion: MET.** The user found that the glasses' `+` button engages SBS 3D mode (the original POC 2 notes assumed no SBS button existed; this was wrong — it just isn't labelled as such). After pressing `+`, the glasses' display switched to 3840×1080. The user restarted the Swift app so its display detection would pick up the new resolution at launch.

### What was observed
- After restart, the app's detection found the glasses display at 3840×1080 and opened the borderless window at full size.
- Two white quads at offset = 0 (each centered in its respective 1920-wide half) **fused into a single floating white square immediately**, with no IPD adjustment needed.
- Pressing `]` (right arrow) — squares move outward — broke fusion back into two squares, confirming the IPD adjustment is wired up correctly and the single-square view at offset 0 is genuine fusion, not coincidence.
- Subjective experience: "white square in a grey background, far screen" — i.e. the perceived square is at convergence-at-infinity, floating in space against the rendered dark-gray clear color. Comfortable for short viewing; mild vergence-accommodation conflict (eyes converge to infinity but focus on the lens optics) noted as "kinda weird," consistent with normal first-time stereoscopic adjustment.
- The macOS menu bar is visible at the top of the glasses display. This is normal multi-display behavior (macOS shows the menu bar on all displays by default), not a SBS-mode issue. Can be hidden later via `NSApplication.shared.presentationOptions = .hideMenuBar`.

### Personal IPD calibration
**Offset = 0 pixels.** User's IPD and the Air 2 Pro's optics happen to fuse cleanly at exactly-mirrored positions. This is the baseline value for the real app.

### Final measurements
- Display resolution detected (after restart in SBS): **3840×1080**.
- Refresh rate: not separately recorded.
- Final IPD offset: **0 px** (no adjustment needed).
- Subjective: sharp, comfortable, mild vergence-accommodation conflict but normal.

### Resolved open questions from the original conclusion
1. POC 2.5 (USB HID SBS toggle) is **not blocking** — the `+` button works for testing. POC 2.5 is still worth doing for the real app (so users don't have to press a button to start) but it's no longer on the critical path.
2. SBS toggle command research is not needed for POC 2 itself; deferred to POC 2.5 (or to the real app's launch flow).
3. BetterDisplay workaround not needed — the native + button works.

### Open questions for POC 3
- The square felt "far" (convergence at infinity). For the real app, do we want the apparent screen distance to be at infinity, or at a closer 1–2m? Affects what IPD offset we default to.
- The vergence-accommodation conflict at infinity is mild; will it become uncomfortable over longer sessions? POC 3 / Phase 4 wearing-it-for-an-hour test will tell us.
