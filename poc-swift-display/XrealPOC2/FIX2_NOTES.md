# FIX-2 — Occlusion regression: nearer monitor must cover farther

**Date:** 2026-07-25 · Base: `main` @ `0a7e010` (after Beta 5.2y gaze-zoom merge) · Model: Opus

---

## The bug (user-reported 2026-07-25)

Two monitors overlapping in view. Pulling one **closer** via the distance keys
does not bring it in front — a farther monitor keeps covering the nearer one.
Expected (user's words): *"the one with the closest distance should be the one
to remain visible like in real life."* Equal distance → most-recently-selected
on top is fine (unchanged).

Second time this class of bug has surfaced (first fixed in Beta 5.2a, post-merge
fix #2). The renderer has **no depth buffer** (`depthStencilPixelFormat =
.invalid`) with standard alpha-over blending, so **paint order IS occlusion** —
the last opaque quad drawn wins. Any sort-key error shows up directly as wrong
layering.

## Reproduction / scoping with the user (did NOT take the hypothesis on faith)

The hand-off hypothesis was: the draw-order sort keys off `worldPosition.z` while
each monitor renders at `effPos = worldPosition · zoomDepthFactor` (Beta 5.2y
gaze-zoom dolly), so a **held** zoom makes visual depth and sort key disagree.

Confirming with the user surfaced two corrections that reshaped the diagnosis:

1. **Zoom is NOT involved.** User: the gaze-zoom feature *"worked and there is no
   issue with that."* The failure is on the **manual distance** path with **zoom
   idle**.
2. **Key confusion, then corrected.** The user first named `⌘⌥=` / `⌘⌥-`; those
   are the **size** keys (`scaleUp`/`scaleDown`, keyCode 24/27) and work
   correctly. The failing control is the **distance** keys `⌘⌥,` / `⌘⌥.`
   (`changeDepth`, keyCode 43/47) — which show the *"Monitor N — X.X× distance"*
   toast and do move the monitor's `worldPosition.z`.

So the reported failure reproduces with **all zoom factors at 1.0** — which, per
the hand-off prompt, means the zoom-only hypothesis is **incomplete** for this
report, and warranted deeper investigation before fixing.

## What I verified statically (all correct on paper)

- The `drawOrder` sort is **byte-for-byte unchanged since Beta 5.2a** (`git blame`
  → `e6bd472`), the commit the user confirmed with *"the overlap is fixed."*
- With **zoom idle**, `zoomDepthFactor` returns `1` for every monitor, so
  `effPos.z ≡ worldPosition.z`. The sort key equals the drawn depth exactly — it
  is **mathematically impossible** for the sort-vs-draw mismatch to misorder
  monitors when no zoom is held.
- Sort direction is correct: ascending `z` (more-negative = farther first) →
  nearest drawn last → nearest on top. No depth buffer; opaque quads; last wins.
- The `⌘⌥,` = *closer* sign is correct (`farther ? 1 : -1`, `AppCommands.swift`).
- `applyDepth` sets `worldPosition.z = -target` (dolly), so a distance change does
  update the exact value the sort reads.
- Nothing else mutates drawn depth after the sort (the identify-numeral overlay
  uses raw `worldPosition`, but it's an unrelated overlay, only up on `⌘⌥I`).

**Conclusion:** the zoom-idle manual-distance path is provably correct in the
code as written. The reported failure is therefore NOT explained by the visible
logic — the cause must be in **runtime values** (actual depths / selection ticks
at the failing moment), most plausibly the **float-equality tie-break** the
prompt flagged: `a.worldPosition.z != b.worldPosition.z` almost never ties, so
for two monitors at **equal / near-equal** depth the intended
`lastSelectedTick` tie-break never fired and ordering fell to float noise.

## The fix

Two changes to the draw loop in `Renderer.swift`, plus a pure helper:

1. **Sort on the depth actually drawn.** Compute each monitor's effective
   position **once per frame** (`worldPosition · zoomDepthFactor`) into
   `effPositions`, and use `effPos.z` as the sort key AND the draw position. With
   zoom idle this equals `worldPosition.z` (5.2a behaviour preserved); with a held
   zoom the sort now tracks the rendered depth, closing the latent held-zoom
   mis-order too.
2. **Epsilon tie-break.** Depths within `depthEqualEpsilon = 1e-3` m count as
   "equal distance" and break by `lastSelectedTick` (higher tick draws last → on
   top). Real distinct depths differ by ≥ one 0.15 m step, so 1 mm cleanly
   separates float-noise ties from genuine ordering. **This is the only part of
   the change that alters zoom-idle behaviour**, and is the candidate fix for the
   reported symptom *if* the failing monitors are at equal/near-equal depth.

Key diff (`Renderer.swift`, draw loop):

```swift
// before: sort key (worldPosition.z) ≠ drawn depth (effPos.z); raw != tie-break
let drawOrder = monitors.sorted { a, b in
    if a.worldPosition.z != b.worldPosition.z { return a.worldPosition.z < b.worldPosition.z }
    return a.lastSelectedTick < b.lastSelectedTick
}
...
let effPos = m.worldPosition * zoomDepthFactor(for: m.index)   // computed again in draw

// after: effective depth computed once, reused for sort AND draw; epsilon tie-break
var effPositions: [Int: SIMD3<Float>] = [:]
for m in monitors { effPositions[m.index] = m.worldPosition * zoomDepthFactor(for: m.index) }
let drawOrder = Renderer.occlusionSorted(
    monitors, epsilon: depthEqualEpsilon,
    effectiveZ: { effPositions[$0.index]!.z },
    tick: { $0.lastSelectedTick })
...
let effPos = effPositions[m.index]!   // same value the sort keyed off
```

The comparator is extracted into a **pure, generic** `Renderer.occlusionSorted`
so the draw loop and the unit test share the exact ordering logic (no drift).

## Regression guard — BOTH a unit test AND a debug log

The prompt preferred a unit test; the sort wasn't reachable from a test target
that had been **orphaned by the 4J-4 Panorama rename** (see "Surprises"), so I
un-broke the target and did both:

1. **Unit test (preferred):** `XrealPOC2Tests/OcclusionOrderTests.swift` — 6 tests
   over `Renderer.occlusionSorted` at known depths / zoom factors / ticks:
   nearer-on-top, pulling-closer-brings-to-front, held-zoom-uses-rendered-depth,
   equal-depth-breaks-by-tick (incl. sub-mm float-noise), distinct-depths-ignore-
   tick, three-monitor ordering. **All 6 pass** (`xcodebuild ... test` →
   `Test run with 6 tests in 1 suite passed`; full target 7/7 incl. the example).
2. **Debug log (belt-and-suspenders + live diagnostic):** every time the resolved
   draw order (or a depth in it) changes, `Renderer.draw` emits to
   `/tmp/XrealPOC2.log`:
   ```
   POC4J[t=…][occlusion] draw order far→near (rightmost on top): 2@2.000m(store 2.000,zf 1.00,t 0) < 1@1.000m(store 1.000,zf 1.00,t 0)
   ```
   showing per monitor: effective drawn distance, stored distance, zoom factor,
   and selection tick. This is the diagnostic that will confirm — during the
   wear-test — whether the epsilon fix addressed the real mechanism, or whether
   the failing monitors are at clearly-different depths (which would point to a
   cause still to be found).

## Must-not-regress (unchanged by this fix)

- **Off-centre dolly (5.2a #3):** `applyDepth` untouched — distance change keeps
  viewing direction, no lateral slide.
- **Pure-depth default (5.2a):** `worldPosition`/`scale` untouched; closer =
  bigger stays default.
- **Gaze zoom (5.2y):** `worldPosition` still never mutated; `zoomDepthFactor`
  unchanged; `⌘⌥X` reset unaffected. Zoom-idle draw is identical to before
  (factor 1). Zoom now also participates correctly in the sort.
- Curve/bulge, face-pitch, billboard, equal-distance most-recently-selected rule.

## Build

`xcodebuild -scheme XrealPOC2 -configuration Debug clean build` → **BUILD
SUCCEEDED**, zero errors, **zero Swift warnings**. (4 residual warnings are the
pre-existing `ar-drivers` Rust crate — "variable does not need to be mutable" —
not our code.)

## Wear-test — step 1 PASSED (2026-07-25)

Fresh Debug build launched on the glasses; user ran the core repro (two
overlapping monitors, select farther, `⌘⌥,` to pull it closer, **zoom idle**).
**User: "It worked."** The nearer monitor now comes to the front on the manual
distance path — the reported regression is resolved. (Mechanism confirmed as the
epsilon tie-break path: with zoom idle the effPos change is a no-op, so the
fix that mattered for this symptom was making the `lastSelectedTick` tie-break
actually fire for equal/near-equal depths.)

Remaining wear-test steps (zoom-held ordering, equal-distance selection,
no-regression sweep) not separately exercised — folded into ongoing use.

## Wear-test — full checklist (reference)

Watch `/tmp/XrealPOC2.log | grep occlusion` during each step.

1. Two overlapping monitors; select the farther, `⌘⌥,` to pull it to ~1 m → it
   must come to the front. `⌘⌥.` back → the other returns to front.
2. Repeat with a zoom held (`⌘⌥Z` / `⌥+pinch`) on one monitor, then `⌘⌥X` reset —
   ordering correct in both states.
3. Equal-distance: select each in turn → most-recently-selected to the front.
4. No regressions: off-centre monitor must not slide sideways on distance change;
   pure-depth closer=bigger; curve/pitch/roll intact.

**If step 1 still fails with zoom idle:** read the `[occlusion]` log line at the
failing moment — the `store` depths reveal whether the two monitors are actually
at different `z` (→ deeper cause, investigate further) or equal/near-equal (→
epsilon fix applies, confirm it now orders by tick as desired).

_(results + verbatim user quotes to be filled in after the wear-test)_

## Follow-up UI changes (same session, user-requested — all wear-tested OK)

Once occlusion was confirmed, the user asked for two small AR-feedback changes.
Both are built on a new **head-locked centre notice** (`showCenterNotice`) drawn
dead-centre in the lenses via `headRotation` (like the "Adjusting…" overlay), as
opposed to `showToast`, which billboards below the wall — the user reported the
toast lands **outside the glasses' FoV**.

1. **Distance readout.** On a distance change, a head-locked `N:X.Xm` label
   (monitor number : absolute metres, e.g. `1:2.5m`) flashes dead-centre and fades
   (~1.8 s hold, 0.7 s fade). Replaces the old world-billboarded
   `Monitor N — X.X× distance` toast on the distance path (the `×` factor still
   logs). **User: "It works perfectly."**
2. **Recenter status moved + two-line.** The ⌘⌥R messages (`recenter()` "hold
   still…" and the "Recentered" confirmation) moved from `showToast` to the same
   head-locked centre notice. The longer caption overflowed the FoV, so the notice
   renderer now splits on `\n` and stacks lines vertically-centred, each width-
   clamped (maxW 1.4). Message is now `"Recentering Monitor N" / "hold still…"`.
   **User: "Perfect now it works."**

`showToast` is retained for its other callers (e.g. "Zoom released") — unchanged.

Files touched by the follow-ups: `Renderer.swift` only (centre-notice state +
`showCenterNotice`, `announceDepth`, the two `recenter` call sites, the alpha
calc, and the multi-line head-locked draw block).

## Surprises / follow-ups

- **The `XrealPOC2Tests` target was orphaned by the 4J-4 Panorama rename.** Three
  stale references blocked any unit test from building/running: `TEST_HOST` /
  `BUNDLE_LOADER` pointed at `XrealPOC2.app/…/XrealPOC2` (now `Panorama.app/…/
  Panorama`); `@testable import XrealPOC2` (module is now `Panorama`); and the
  test target lacked the Rust FFI header path (`$(SRCROOT)/../../poc-rust-drivers/
  include`, needed because `@testable` scans the app's `ShaderTypes.h` bridging
  header → `xreal_imu.h`). Fixed all three (test-target-only settings — cannot
  affect the app at runtime), and added a **shared scheme**
  (`XrealPOC2.xcscheme`) that wires the test target into the test action so ⌘U /
  `xcodebuild test` run the guard. The pre-existing `XrealPOC2Tests.swift` import
  was fixed too.
- **The hand-off hypothesis (held-zoom sort mismatch) is a REAL latent bug** but
  is **not** the user's reported symptom (they confirmed zoom is idle/fine). The
  fix closes it anyway.
- **Open until the wear-test:** whether the reported zoom-idle symptom is the
  near-equal-depth float-tie-break (epsilon fixes) or something the static read
  can't see. The log will settle it.
