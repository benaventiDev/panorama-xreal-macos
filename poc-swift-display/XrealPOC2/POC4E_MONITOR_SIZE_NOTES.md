# POC 4E — Monitor size + Y-axis billboard test

Two renderer-side knobs on top of POC 4D's full-billboard quad: a
uniform aspect-preserving resize, and a toggle between the existing
full-billboard model matrix and a yaw-only variant that keeps the
quad world-vertical under head roll/pitch (the "wall-mounted monitor"
feel). The Y-axis-only billboard was the explicit open item out of
POC 4D's wear-test; the resize is the next obvious knob once the
billboarding is solved.

No Rust changes, no new system APIs, no entitlements — renderer
state + key bindings only.

## Outcome: A

Both features verified in a wear-test. The yaw-only billboard was a
strong enough win that the user asked to make it the new default,
which we did — `B` now toggles `yaw-only ⇄ full` rather than the
other way around.

## Code changes

### `XrealPOC2/Renderer.swift`

Three pieces of new state + two new public methods + one new matrix
helper. The model-matrix composition picks up the new scale and
billboard rotation.

```swift
// Uniform aspect-preserving scale. Bounds chosen for wear-test design space:
// 0.25× ≈ 0.2 m wide (smallest still-readable), 10.0× = 8 m wide (giant).
private var quadScale: Float = 1.0
private let minQuadScale: Float = 0.25
private let maxQuadScale: Float = 10.0
private let baseQuadWidth:  Float = 0.8
private let baseQuadHeight: Float = 0.45

// Default `.yawOnly` after the wear-test (see below).
enum BillboardMode { case full, yawOnly }
var billboardMode: BillboardMode = .yawOnly
```

`adjustQuadScale(by:)` multiplies in (clamped) and logs the new size
in meters. `toggleBillboardMode()` flips the enum and logs which
mode is now active so the wear-tester can confirm.

The matrix helper:

```swift
private func uniformScaleMatrix(_ s: Float) -> float4x4 {
    return float4x4(columns: (
        SIMD4(s, 0, 0, 0),
        SIMD4(0, s, 0, 0),
        SIMD4(0, 0, s, 0),
        SIMD4(0, 0, 0, 1)
    ))
}
```

In `draw(in:)`, after the existing NED→Metal conjugation yields
`renderRot` in the renderer's coordinate frame, branch on the mode
to compute a separate `billboardRotation`. The full view matrix
still uses the unmodified `headRotation` so the world looks right
relative to head pose; only the model uses `billboardRotation`:

```swift
switch billboardMode {
case .full:
    billboardRotation = headRotation
case .yawOnly:
    let qw = renderRot.real
    let qx = renderRot.imag.x
    let qy = renderRot.imag.y
    let qz = renderRot.imag.z
    let yaw = atan2(2 * (qw * qy + qx * qz),
                    1 - 2 * (qy * qy + qx * qx))
    let yawQuat = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
    billboardRotation = float4x4(yawQuat)
}
```

Yaw extraction is done at the quaternion level (not by Euler-
decomposing the matrix), which avoids the gimbal-degenerate cases
the matrix decomposition can hit. The formula is the standard
`atan2(2(w·y + x·z), 1 − 2(y² + x²))` for the Y-axis component; it
worked first try with no sign or axis swap needed once applied to
the post-conjugation `renderRot` (i.e. already in the Metal frame),
so the implementation matches the prompt's suggestion verbatim.

The model becomes:

```swift
let model = translationMatrix(quadWorldPosition)
          * billboardRotation
          * uniformScaleMatrix(quadScale)
```

Composition reading right-to-left: scale the local-space quad
around its origin (so it grows/shrinks symmetrically about its
center, leaving `quadWorldPosition` untouched), rotate to face the
camera (full or yaw-only), translate to the world anchor. Uniform
scale commutes with rotation, so the S↔R order is free; placed S
innermost as the cleanest geometric reading.

### `XrealPOC2/GameViewController.swift`

Three new key cases, no collisions with existing bindings (arrows,
`[` / `]`, `R`, `,` / `.`, Esc):

```swift
case 24:  // = — scale quad up (1.1×, aspect-preserving)
    renderer.adjustQuadScale(by: 1.1)
    return nil
case 27:  // - — scale quad down (0.9×, aspect-preserving)
    renderer.adjustQuadScale(by: 0.9)
    return nil
case 11:  // B — toggle full vs yaw-only billboard
    renderer.toggleBillboardMode()
    return nil
```

### Key choices documented

- **Keys: `=` / `-` / `B`** on the main keyboard. The numpad `+` was
  ruled out (modifier-shifted from `=`, ambiguous on non-numpad
  Macs); `[` / `]` are taken by IPD adjust.
- **Scale step: 1.1× up, 0.9× down.** Per the prompt's suggestion.
  These aren't exact inverses (1.1 × 0.9 = 0.99), so a `=` then `-`
  round-trip drifts by ~1%; acceptable for a testing knob.
- **Scale bounds: 0.25× to 10.0×** (0.2 m to 8 m wide). 25 `=` taps
  from baseline to the ceiling, 14 `-` taps to the floor — a smooth
  ramp without being so coarse that one tap feels jarring.
- **Scale applied via a matrix, not a vertex-buffer rebuild.**
  Vertex buffer stays at 0.8 × 0.45 m; `S(scale)` in the model
  matrix scales each frame. Avoids allocating a fresh buffer per
  keypress and trivially hot-reloads.
- **Yaw extraction is post-NED→Metal.** Pulled from `renderRot`
  (already in the Metal frame), so the `(0, 1, 0)` axis really is
  the world vertical we care about.

## Build verification

- `XcodeRefreshCodeIssuesInFile` on both modified files (Renderer
  and GameViewController): 0 issues.
- Two `BuildProject` runs (one before the wear-test, one after the
  default-flip): both succeeded — 3.3 s and 2.6 s, zero errors,
  zero warnings.

## Wear-test results

### Sanity checks (POC 4D / 4F baseline still working)

> "It worked"

App launched cleanly via the POC 4F auto-setup flow; default quad
size and position match the POC 4D baseline; existing keys (arrows,
`[`/`]`, `R`, `,`/`.`, Esc) still functional.

### Resize (`=` / `-`)

> "ok both = and - worked I can make it as big as I want but too
> big becomes unusable though is good to have the option"

Both directions work, scale stays anchored at the quad's center,
and the user pushed it past the comfortable readable size. Big-end
unusability is expected (text becomes too far in peripheral vision
to track) but the user explicitly wanted the option preserved — the
10× ceiling stays.

### Billboard toggle (`B`)

> "Ok B works it actually looks so much betetter even if I roll my
> head the screen stays locked horizontally I love to have this
> funciton and this is something we should keep, move my head up
> and down work in both modes but is better when I pressed B.
>
> I press B again to put it back as it was but I prefer if the
> default is whatever mode is activated when pressing B"

- Yaw-only behaves correctly: roll the head and the quad stays
  world-vertical. (No sign or axis fix needed — yaw extraction
  worked as-is from the prompt's formula.)
- Pitch up/down works in both modes; yaw-only is preferred even
  for pitch motion.
- Toggle round-trips cleanly.
- User asked us to flip the default to yaw-only — did so
  immediately. `Renderer.swift`'s
  `var billboardMode: BillboardMode = .yawOnly`. Rebuild clean.
  `B` now toggles `yaw-only → full → yaw-only`.

## Open items / follow-ups

1. **Scale at very large sizes** — the user noted the quad becomes
   unusable when too large. Not a bug; it's the expected ergonomic
   limit of a ~46° horizontal FoV display. If we eventually want a
   "giant monitor that's actually readable," that's a different
   problem (head-tracking-aware text reflow, or moving the quad
   farther in Z to subtend the same angular size with more pixels).
   Out of scope here.

2. **Full billboard mode** is now strictly the "alternative" path
   on `B`. Worth flagging that if future work decides yaw-only is
   universally correct for monitor-style content, we could simplify
   by removing the toggle entirely. Keeping the toggle for now
   since it's small and useful for A/B comparisons.

3. **No regressions observed** in arrows / IPD / recenter / depth
   keys during the test session.

## Subjective

The yaw-only behavior is the more "monitor-like" of the two, and
the user's reaction was unambiguous ("so much better … this is
something we should keep"). The full-billboard math from POC 4D
was geometrically correct, but ergonomically the head-roll
cancellation it produces makes the world feel like it's stuck to
the user's face. Yaw-only keeps the world feeling like a world.

The resize is a small thing but makes the AR feel much more
configurable — a real monitor lives at a specific size, and being
able to dial that in for the head pose / viewing distance is what
separates "AR experiment" from "AR workspace."
