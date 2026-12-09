# POC 4E — Monitor size + Y-axis billboard test (Swift session)

You are the Swift implementation session for the Xreal Mac AR app project.
You work in Xcode against the project at:

`<repo-root>/poc-swift-display/XrealPOC2/`

The main planning session has handed you this POC. It is *renderer-only* —
no Rust changes, no new system APIs, no entitlements. The current app
(post-POC 4F) plugs into the glasses, auto-engages SBS, auto-attaches the
window, and renders a live-captured screen onto a world-locked,
full-billboard quad in front of the user.

## Context to read first

Before writing any code, read these files in order so you have the
state of the project in your head:

1. `<repo-root>/poc-swift-display/XrealPOC2/POC4D_POLISH_NOTES.md`
   — billboarding math (`model = T(P) * R_cam`), menu-bar hide, the open
   item about Y-axis-only billboard vs. full billboard.
2. `<repo-root>/poc-swift-display/XrealPOC2/POC4F_AUTO_SETUP_NOTES.md`
   — current launch / attach state machine.
3. `<repo-root>/poc-swift-display/XrealPOC2/Renderer.swift`
   and `AppDelegate.swift` — current quad geometry and key handler.

The current quad dimensions in `Renderer.swift` are `0.8 m × 0.45 m`
(16:9 aspect). Existing keyboard bindings already wired:

- Arrow keys → quad position in world space.
- `[` / `]` → IPD adjustment.
- `R` → recenter (capture new reference quaternion).
- `Esc` → quit.

Pick new keys for this POC that don't collide.

## Goals — two things in this POC

### 1. Uniform-scale resize (aspect-preserving)

Add a pair of keys (suggest `=` / `-` on the main keyboard, since `+` is
ambiguous with the modifier-shifted `=`; or `]` and `[` are taken — pick
whatever feels clean and document it). Pressing them grows / shrinks the
quad uniformly while keeping the 16:9 aspect ratio.

- Scale step should be a fixed multiplier per keypress (e.g. 1.1× up,
  0.9× down). Small enough that holding the key gives a smooth ramp,
  big enough that one tap is a noticeable change.
- Minimum and maximum bounds. Suggested: 0.2 m wide floor, 8 m wide
  ceiling. Just to keep the quad from disappearing or becoming
  cosmically large during testing. Document the bounds you picked.
- The position-locked behavior of the quad must be preserved — scaling
  does not move the quad's anchor in world space. The quad grows /
  shrinks around its center.
- Hot-reload: scale changes take effect on the next frame, no app
  restart.

### 2. Y-axis-only billboard toggle (bundled wear-test)

Add a toggle key (suggest `B`). Tapping it switches the model matrix
between two modes:

- **Full billboard** (current): `model = T(P) * R_cam` — quad always
  faces the eye, including rolling with the head.
- **Yaw-only billboard**: `model = T(P) * R_yaw(R_cam)` — quad rotates
  around world-vertical to face the viewer horizontally, but stays
  upright under pitch and roll (the "wall-mounted monitor" feel).

The yaw extraction: take the current head quaternion `q = (w, x, y, z)`,
project it onto the world-Y axis to get the yaw-only component. One
clean way:

```
let yaw = atan2(2 * (q.w * q.y + q.x * q.z),
                1 - 2 * (q.y * q.y + q.x * q.x))
let R_yaw = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
```

(Sanity-check the formula against the current quaternion convention in
use — there may be a sign or axis swap needed given the NED→Metal
conjugation. If pitch/roll behavior looks wrong in yaw-only mode,
inspect the quaternion first; don't reach for hacks.)

Log the mode change to console so the wear-tester can confirm which
mode is active. Start in **full billboard** (current default) so the
behavior is unchanged at launch.

## Code locations to expect to touch

- `Renderer.swift` — quad vertex generation (parameterize by width/height
  instead of hardcoded 0.8 / 0.45), model-matrix computation (branch on
  the billboard mode), expose state for the AppDelegate to mutate.
- `AppDelegate.swift` — new key bindings, propagate scale + billboard
  state into the renderer.

There is no need to touch shaders, ScreenCaptureKit, the IMU, the Rust
dylib, or the auto-setup state machine.

## Build verification before any wear-test

- `BuildProject` must succeed with zero errors and zero warnings.
- If you introduced warnings, address them before handing off to the
  wear-test.

## Wear-test — REQUIRED. Drive it interactively with the user.

You are NOT done until the user has worn the glasses and confirmed the
behavior. Don't declare success based on the build passing.

Drive the wear-test as a conversation:

1. Ask the user to wear the glasses and confirm the app launched cleanly
   (POC 4F auto-setup state still working).
2. Default quad size + position should look identical to POC 4D / 4F
   baseline. Confirm with the user.
3. Walk them through the new keys. Ask:
   - Does the resize feel smooth?
   - Does the quad stay in position (only the size changes, not the
     center)?
   - Push the size up past where the quad fills the lens FoV. Can they
     read text by turning their head? Is it usable for a "giant
     monitor" workflow, or does it feel nauseating / disorienting?
   - Push the size way down to the minimum. Anything visually broken?
4. Now the billboard test: tap `B` to switch to yaw-only mode. Ask:
   - Roll the head left/right — does the quad stay world-vertical
     (yaw-only) vs. rolling with the head (full)?
   - Pitch up/down — does it feel more natural in one mode or the
     other?
   - Which mode do they prefer for a monitor-style use case?
5. Toggle `B` again to go back to full billboard. Confirm the toggle
   round-trips cleanly.

Capture the user's verbatim feedback for the notes file.

## Notes file — write to this exact path

`<repo-root>/poc-swift-display/XrealPOC2/POC4E_MONITOR_SIZE_NOTES.md`

Structure:

- **What this POC was for** (one paragraph).
- **Code changes** — what files, what changed, with the relevant diffs
  inline (small enough to fit). Document the key choices: which keys,
  what scale step, what min/max bounds, what the yaw extraction looked
  like.
- **Build verification** — confirm the project built clean.
- **Wear-test results** — verbatim user quotes for both the resize
  questions and the billboard questions.
- **Open items / follow-ups** — anything you noticed during the wear-test
  that wasn't in scope.
- **Outcome** — A / B / fail, in the project's usual style.

## Git commit

After the wear-test passes and the notes file is written, **ask the user**
whether to commit. Suggest a message like:

```
POC 4E — uniform-scale resize + Y-axis billboard toggle

- Add =/- keys for aspect-preserving quad scaling (bounds X..Y m)
- Add B key to toggle full billboard vs yaw-only billboard
- See POC4E_MONITOR_SIZE_NOTES.md for wear-test results

```

Do NOT run `git commit` until the user explicitly approves.

If the build fails or the wear-test surfaces a regression, do not commit
— leave the working tree dirty and report the situation back to the user
for the planning session to look at.

## Rules of engagement (carried forward from prior POCs)

- One unknown per POC. This POC has two scoped pieces but both are
  small and well-defined; don't expand the scope.
- Don't assume — verify. If something is unclear (which keys to use,
  whether the yaw formula needs sign adjustment, whether bounds are
  too tight), ask the user before guessing.
- Don't push past the wear-test. If the wear-test surfaces something
  weird, stop and report — don't try to fix on the fly past the POC
  scope.
- Don't commit autonomously.
