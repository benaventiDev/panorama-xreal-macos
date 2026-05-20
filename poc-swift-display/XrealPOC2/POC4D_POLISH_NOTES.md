# POC 4D — Polish: menu bar hide + quad billboarding

Two renderer-side cleanups requested before tackling virtual
displays, plus one follow-on (window level) that came out of the
wear-test. State going in: POC 4B (live ScreenCaptureKit pipeline)
and POC 4C-background (pure-black clear color for see-through)
both done. User confirmed the AR experience "looks awesome" but
flagged two visual issues to fix before adding multiple virtual
displays.

## Issues addressed

1. The macOS menu bar (with the clock) was visible across the top
   of the glasses display, bleeding into the AR view. Known issue
   from POC 2, never addressed until now.
2. The world-locked rectangle foreshortened (became a diamond)
   when viewed off-axis. Geometrically correct for a rigid 3D
   quad, but unergonomic for a "monitor" use case — the user
   wants the rectangle to stay rectangular at every viewing angle
   while remaining position-locked in world space.
3. (Discovered during wear-test.) Even with the menu bar hidden,
   a thin strip of macOS desktop background was still visible at
   the bottom of the glasses display, where the `.normal`-level
   borderless window couldn't draw over the system-reserved area
   at the bottom edge.

## Code changes

### 1. Hide the macOS menu bar — `XrealPOC2/AppDelegate.swift`

Added in `applicationDidFinishLaunching(_:)`, immediately after
`configureWindow(on: targetScreen)`:

```swift
NSApplication.shared.presentationOptions = [.hideMenuBar, .hideDock]
```

First attempt used `[.hideMenuBar]` alone, which threw
`NSInvalidArgumentException: NSApplicationPresentationHideMenuBar
specified without NSApplicationPresentationHideDock`. AppKit
requires that `.hideMenuBar` be paired with `.hideDock` in the
same options set. The exception fired during
`applicationDidFinishLaunching` *before* `startIMU()` ran, which
manifested visually as a second symptom: the quad wouldn't react
to head movement at all (IMU was never initialized, so
`headRotation` stayed identity). Adding `.hideDock` fixed both
issues at once.

The setting is system-wide while the app is foregrounded; both
bars return automatically when the app loses focus or quits.

File: `XrealPOC2/AppDelegate.swift:26-32`

### 2. Full-billboard model matrix — `XrealPOC2/Renderer.swift`

Changed the model matrix in `draw(in:)` from a pure translation:

```swift
let model = translationMatrix(quadWorldPosition)
```

to translation × camera rotation:

```swift
let model = translationMatrix(quadWorldPosition) * headRotation
```

Math: with `view = R_cam.inverse * T(IPD)` and
`model = T(P) * R_cam`, the combined `view * model` ends up
applying no net rotation to the quad's local axes in eye space —
the `R_cam` from the model and the `R_cam.inverse` from the view
cancel — so the quad always appears axis-aligned to the eye
regardless of head orientation. Position remains world-locked
because the translation `T(P)` stays in the model matrix and is
not modified by the rotation cancellation.

Composition order matters: `T(P) * R_cam` (rotate-first, then
translate). The reverse would translate the quad while still
rotating it relative to the origin, which is not what we want.

File: `XrealPOC2/Renderer.swift:327-336`

### 3. Window level → `.statusBar` — `XrealPOC2/AppDelegate.swift`

Bumped from `.normal` to `.statusBar` inside `configureWindow(...)`:

```swift
window.level = .statusBar
```

`.statusBar` (rawValue 25) sits above the menu-bar layer (24), so
the borderless window now draws over the reserved bottom strip
where the Dock would otherwise live, eliminating the hairline of
desktop background that was visible there. `.statusBar` is still
below `.screenSaver`, so Cmd+Tab keeps working and we don't lose
the ability to switch out for debugging. Confirmed by user during
the wear-test that Cmd+Tab still functions.

File: `XrealPOC2/AppDelegate.swift:170-178`

### What was NOT touched

- Live ScreenCaptureKit pipeline (POC 4B).
- Fragment shader / texture sampling.
- Reference-quaternion capture / stability gate (2° threshold).
- Motion prediction at 20 ms.
- Arrow-key positioning, IPD adjustment, recenter (R), escape.
- Rust pipeline (`MagMode::Off`, NED frame).
- Quad geometry (0.8 m × 0.45 m, 16:9).
- POC 4C's clear color = black.

## Build verification

- `XcodeRefreshCodeIssuesInFile` on both modified files: 0 issues.
- Three `BuildProject` runs (one per change): all succeeded with
  no errors and no warnings (10.5 s, 2.1 s, 2.3 s).

Cannot self-verify the visuals without the glasses — that's the
user's part. AppKit menu-inconsistency warnings appeared in the
console after setting `presentationOptions`; these are benign and
are a pre-existing artifact of the storyboard's auto-generated
main menu (File / Edit / Format / View / Window / Help) — they
were triggered, not caused, by the new presentation-options call.
Left untouched in this session; see Open Items.

## User wear-test observations

1. **Menu bar gone from the AR view?**
   > Yes — "the menu bar is gone".

2. **Yaw left/right: does the rectangle stay rectangular?**
   > Yes — "works as expected". Rectangle stays rectangular at
   > off-axis viewing angles. The original diamond/foreshortening
   > issue is resolved.

3. **World-lock for position still holds?**
   > Yes — "works as expected". The rectangle slides through view
   > as the head turns; position is still world-locked.

4. **Pitch up/down — does it feel natural?**
   > Yes — "works as expected".

5. **Roll behavior — ambiguous.**
   > Initial wear-test report: "when I roll my head to the left or
   > right it does not contrarrest the move anymore." This is the
   > expected outcome of full-billboard composition `T(P) * R_cam`
   > on roll: the quad rolls with the head instead of staying
   > world-vertical.
   >
   > Follow-up report from the user: "yes to all it work as
   > expected except for the bar in the down part of the screen,"
   > which contradicts the initial roll complaint. The user did
   > not explicitly clarify which read is the final one. Treating
   > this as an open item because the full-billboard behavior is
   > unambiguously what the math produces and was preemptively
   > flagged in the plan as the likely ergonomic concern for
   > monitor-style use.

6. **Bottom strip (after the `.statusBar` bump).**
   > "Done" — strip gone. Cmd+Tab confirmed still working.

## Outcome

**A-with-flag.** The two originally-requested fixes both landed
clean (menu bar hidden, billboarding restored rectangular shape at
off-axis yaw without breaking world-lock for position). The
window-level bump cleared the residual bottom strip that the menu
bar fix exposed. Net AR experience is meaningfully cleaner.

The flag: the roll behavior of full billboarding is the planned
Outcome B concern (quad rolls with the head). User feedback on
this point was contradictory between reports and so is left for
the planning session to decide:

- Keep full billboard (simple, correct math, but quad rolls and
  tilts with the head — fine for casual viewing, potentially
  disorienting when the head is meaningfully tilted).
- Switch to Y-axis-only billboard (quad rotates around world
  vertical to face viewer horizontally; stays upright under pitch
  and roll — the classic "wall-mounted monitor" feel).

This is not regressed work — the user opted into the change and
the immediate visual symptom (diamond shape on yaw) is gone.
Y-axis-only is an *additional* refinement, not a fix.

## Subjective

Cleaner. The bezel-free, menu-bar-free, dock-bar-free fullscreen
makes the AR view feel like a proper headset display rather than
"a Mac window on the glasses." Yaw billboarding makes text on the
quad legible at viewing angles where it was previously squashed.
Ready to tackle virtual displays.

## Open items for the planning session

1. **Y-axis-only billboard vs. full billboard.** Decide based on a
   second wear-test that explicitly exercises head roll and pitch
   with a longer dwell. If full billboard's roll/tilt feels wrong
   in any reasonable viewing position, switch the model matrix
   from `T(P) * R_cam` to `T(P) * R_yaw(R_cam)` where `R_yaw` is
   the yaw-only component of the head rotation. Cost: ~10 lines
   (extract yaw from quaternion, build a Y-axis rotation).

2. **AppKit menu-inconsistency warnings.** Storyboard auto-creates
   File/Edit/Format/View/Window/Help submenus that the app never
   uses. The warnings are harmless but noisy in the console. Two
   options: (a) set `NSApp.mainMenu = nil` after launch to wipe
   the menu structure entirely, or (b) edit the storyboard to
   remove the main menu definition. Both are tiny changes, neither
   was applied in this session because it was outside the
   "two changes only" constraint.

3. **Multiple virtual displays.** The original motivation for this
   polish pass. With one quad working clean, the next session can
   start designing the multi-quad layout (workspace concept,
   per-quad source binding, focus management).
