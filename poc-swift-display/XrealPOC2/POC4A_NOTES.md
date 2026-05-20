# POC 4A — Textured Quad + Arrow-Key Movement

Bridge between the world-locked MVP (POC 3) and live-window capture
(POC 4B). Switch the white square to a textured 16:9 rectangle and
allow arrow-key repositioning.

## Test image

- Path: `XrealPOC2/XrealPOC2/test-image.png`
- Dimensions: 1920 × 1080 (16:9)
- Source: synthetic, generated programmatically by
  `/tmp/gen_test_image.swift` using AppKit's NSBitmapImageRep +
  NSAttributedString.
- Content: a Terminal-styled image with a faux `swift build` output,
  `git log`, a README excerpt, and a keybindings table — chosen to
  have plenty of fine monospace text at varying font weights so
  readability/sharpness is easy to judge.

The user can replace this image with a real screenshot any time —
the renderer just loads whatever PNG is at that path at startup.

## Code changes

### `Shaders.metal`
- `VertexOut` gains a `float2 uv` interpolant.
- `vertexShader` now takes a third buffer at slot 2 (`constant float2 *uvs`)
  and passes the UV through.
- `fragmentShader` now takes `texture2d<float>` + `sampler` and returns
  `tex.sample(texSampler, in.uv)` instead of constant white.

### `Renderer.swift`
- Two vertex buffers (positions at slot 0, UVs at slot 2) instead of
  one — keeps each buffer's element layout trivial, avoids struct
  alignment surprises.
- Quad geometry: local-space, centered at origin, **0.8 m × 0.45 m**
  (16:9). UVs are flipped on v so PNG top-left maps to quad top-left.
- New `texture: MTLTexture` loaded once via `MTKTextureLoader` from
  `test-image.png` in the main bundle, with mipmaps and sRGB.
- New `samplerState: MTLSamplerState` — linear min/mag/mip, clamp-to-edge.
- New `quadWorldPosition: SIMD3<Float>` (initial `(0, 0, -2)`),
  applied as a model translation: `MVP = projection · view · model`.
  View still composes head-rotation inverse with per-eye IPD; model
  is just a translation of the quad in world space. World-lock math
  is identical to POC 3 — head rotation is independent of where the
  quad sits.
- New `adjustQuadPosition(by:)` method. Clamps `z ≤ -0.3` so the
  quad can never cross past the camera.

### `GameViewController.swift`
- Six new keyCodes mapped through to `adjustQuadPosition(by:)`:
  - 123 `←` → `(-0.05, 0, 0)`
  - 124 `→` → `(+0.05, 0, 0)`
  - 125 `↓` → `(0, -0.05, 0)`
  - 126 `↑` → `(0, +0.05, 0)`
  - 43  `,` → `(0, 0, -0.10)` (farther)
  - 47  `.` → `(0, 0, +0.10)` (closer, clamped at z = -0.3)
- All existing keys preserved: `[`/`]` IPD, `R` recenter, `Esc` quit.

### Not touched (per POC plan)
- Rust pipeline / `libxreal_imu.dylib` — unchanged. Mag still off.
- `XrealIMU.swift`, `ShaderTypes.h`, `AppDelegate.swift` — unchanged.
- Quaternion math: NED → Metal conjugation, prediction-ahead = 20 ms,
  stability-based reference capture — all unchanged.
- Per-eye view construction and projection matrix — unchanged.

## Default quad size and final user-chosen position

- Default: 0.8 m wide × 0.45 m tall (16:9), centered at world
  position `(0, 0, -2)` — i.e., 2 m straight ahead at eye level.
- Final user-chosen position: TBD (filled in after test step 4).

## Test results

To be filled in during interactive testing with the glasses worn.

### Step 1: image renders
- Visible: yes — Terminal rectangle floating ~2 m ahead.
- Readable / blurry / sized: text was easy to read at the default
  0.8 × 0.45 m, 2 m placement. No reported blur or sizing issue.

### Step 2: world-lock per axis
- Pitch up / down: smooth, stays world-locked.
- Roll left: smooth, stays world-locked.
- Yaw left/right + roll right: not separately tested — user reported
  the sweep felt "smooth everywhere" without splitting per axis. No
  regressions vs. POC 3's white-square world-lock.

### Step 3: arrow keys
- `←` `→` `↑` `↓` `,` `.`: all six directions moved the quad as
  expected. User reported "all the arrows worked".

### Step 4: place-and-orbit
- Chosen placement: not separately recorded — user moved the quad
  and rotated their head across several angles after moving; quad
  stayed locked at its new world position.
- World-lock at new placement: ✓ "moved my head several angles and
  it worked as expected" — confirms the model translation composes
  cleanly with the head-rotation view matrix (`MVP = P · V · M`).

## Subjective

- Readability of text: easy to read at default size/distance.
- Comfort: no issues reported during the test sequence.
- Chromatic fringing / aberration: none reported.

## Outcome

**A** — image renders cleanly, world-lock works at all positions,
arrow keys move correctly. POC 4A is done. Texture pipeline +
movable model translation are validated and ready for POC 4B
(swap the static texture for a live capture source).

## Notes for POC 4B (live capture)

The texture-loading path is now in place. POC 4B is mostly about
swapping the texture source: instead of `MTKTextureLoader.newTexture(URL:)`
once at init, we need a per-frame texture update from a captured
window/display via ScreenCaptureKit. Considerations that already
matter today:

- `texture` is currently `let` — for live capture it'll need to be
  `var` (or a small ring of textures we rotate per frame to avoid
  GPU/CPU contention).
- `MTKTextureLoader` produces sRGB textures with mipmaps. A live
  capture path won't have mipmaps regenerated per frame — drop them
  or generate via a blit encoder if shimmering becomes visible.
- UV layout already accounts for top-left image origin. CoreGraphics /
  ScreenCaptureKit produces top-left-origin frames too, so no flip
  required.
- The 16:9 quad aspect matches typical capture aspect. If we capture
  a non-16:9 window, either letterbox in the texture or recompute
  the quad's local dimensions to match the source aspect.
- Quad position state survives texture changes — placement and
  capture source are independent.
- Sampler is linear/clamp — good for live content too.
