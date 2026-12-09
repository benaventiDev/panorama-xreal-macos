# FIX-2 — Occlusion regression: nearer monitor must cover farther

**Run this with: Opus.** Spec-driven bug fix — the plan and notes already
contain the answer; no research or architecture decision needed.

**Environment:** run this in the **Claude Code extension inside Xcode** (it
needs to build, run `git`, and drive a wear-test on the Mac). Do not run it in
a sandboxed desktop session.

You are a Swift implementation session for the Panorama / XrealPOC2 Mac AR app.
This is a small, focused regression fix. Do not expand scope.

---

## Paths

**Swift project:**
`<repo-root>/poc-swift-display/XrealPOC2/`

**Read before changing anything:**

1. `<repo-root>/poc-swift-display/XrealPOC2/XrealPOC2/BETA52A_NOTES.md`
   — section **"Post-merge wear-test fixes (2026-07-16, on main)"**, items 2
   and 3. Item 2 is the original occlusion fix you are repairing; item 3
   (off-centre dolly) must not regress.
2. `<repo-root>/poc-swift-display/XrealPOC2/BETA52Y_NOTES.md`
   — the gaze-zoom feature, which introduced the render-time dolly implicated
   here. Note its constant `zoomMinDepthFactor = 0.45`.
3. `<repo-root>/planning/xreal-mac-app-pocs.md`
   — the bug entry "**NEW BUG — REGRESSION (user-reported 2026-07-25)**" in the
   BETA 5 section.

**Write your findings to:**
`<repo-root>/poc-swift-display/XrealPOC2/FIX2_NOTES.md`

---

## The bug (user-reported 2026-07-25)

With two monitors overlapping in view, pulling one **closer** (e.g. 2 m → 1 m)
does not bring it in front — it stays behind the farther one.

Expected, in the user's words: *"the one with the closest distance should be
the one to remain visible like in real life."* For **exactly equal** distance
the user is happy with the current behaviour (most-recently-selected in front).

This regresses Beta 5.2a post-merge fix #2, which the user had confirmed with
*"the overlap is fixed."* The renderer has **no depth buffer**, so paint order
*is* the occlusion — any error in the sort key shows up directly as wrong
layering.

## What I already found (verify, don't take on faith)

In `XrealPOC2/Renderer.swift`, the draw loop (~line 1229) sorts:

```swift
let drawOrder = monitors.sorted { a, b in
    if a.worldPosition.z != b.worldPosition.z {
        return a.worldPosition.z < b.worldPosition.z
    }
    return a.lastSelectedTick < b.lastSelectedTick
}
```

…but a few lines later (~1251) each monitor is actually **rendered** at a
zoom-adjusted position:

```swift
let effPos = m.worldPosition * zoomDepthFactor(for: m.index)
```

**So the sort key (`worldPosition.z`) is not the depth the monitor is drawn at
(`effPos.z`).** Whenever any monitor has a non-1.0 zoom factor, visual depth
and paint order disagree — and because Beta 5.2y's default "Analog / grow &
hold anywhere" feel *holds* a zoom indefinitely until ⌘⌥X, a monitor can sit
zoomed (up to ~2.2× nearer) for the whole session while still being sorted by
its un-zoomed depth. That plausibly produces exactly the reported symptom.

Two secondary concerns to judge while you're in there:

- **Float equality** — `a.worldPosition.z != b.worldPosition.z` means the
  `lastSelectedTick` tie-break almost never fires, since exactly-equal floats
  are rare. The user explicitly wants the tie-break to work for equal
  distances, so an epsilon comparison is likely warranted.
- Confirm whether anything else mutates the drawn depth after the sort.

**First, reproduce and confirm the mechanism with the user** — in particular
ask whether a zoom was active (or had been left held) when they saw it, and
try it both with zoom idle and zoom held. If it reproduces with *all* zoom
factors at 1.0, my mechanism is incomplete and you should investigate further
before fixing. Report what you find either way.

## The fix

Sort on **the same depth actually used to render** (the zoom-adjusted
position), with an epsilon-based tie-break falling through to
`lastSelectedTick`. Compute each monitor's effective position once per frame
and reuse it for both the sort and the draw, rather than computing it twice.

Do **not** add a depth buffer to solve this. It would be a much larger change
touching the curve/bulge geometry and panel alpha, and the back-to-front paint
model is deliberate and documented.

## Must not regress

- **Off-centre dolly (5.2a fix #3):** changing distance keeps a monitor's
  viewing *direction* fixed; it must not slide sideways.
- **Pure-depth default (5.2a):** closer = bigger; keep-apparent stays the
  opt-in toggle / ⇧ modifier.
- **Gaze zoom (5.2y):** `worldPosition` is never mutated; release restores the
  exact layout; ⌘⌥X resets. Zoom must still grow the monitor in place around
  where you're looking.
- Curve/bulge and face-pitch behaviour, and the equal-distance
  most-recently-selected-on-top rule.

## Regression guard

This is the second time this surfaced, so leave something behind that catches
it a third time. A unit test over the ordering function is preferred (feed
monitors at known depths and zoom factors, assert the resulting order); if the
sort isn't reachable from a test target without undue refactoring, add a
debug-level log of the resolved draw order with effective depths, and say in
the notes which you chose and why.

## Wear-test (interactive — drive it with the user)

Build clean (zero errors, zero warnings), then walk the user through, wearing
the glasses:

1. Two overlapping monitors; pull one from ~2 m to ~1 m → the nearer one must
   come to the front. Then push it back → the other returns to front.
2. Same test with a zoom held on one monitor (⌘⌥Z or ⌥+pinch), then with ⌘⌥X
   reset — ordering must stay correct in both states.
3. Equal-distance case: select each in turn → the most-recently-selected comes
   to the front.
4. Confirm no regressions in the "must not regress" list above — especially
   that an off-centre monitor doesn't slide sideways on distance change.

Capture verbatim user feedback.

## Notes file + commit

Write `FIX2_NOTES.md` covering: the confirmed root cause (and whether my
hypothesis held), the fix with the key diff, the regression guard you added,
wear-test results with verbatim quotes, and any surprises or follow-ups.

Then **ask the user** whether to commit; suggest a message like:

```
FIX-2: occlusion — sort draw order by rendered (zoom-adjusted) depth

- Draw-order sort keyed off worldPosition.z while monitors render at effPos.z
  (Beta 5.2y gaze-zoom dolly), so a nearer monitor could paint behind a farther one
- Sort now uses the same effective depth as the draw, epsilon tie-break to lastSelectedTick
- Regression guard added; 5.2a dolly + pure-depth and 5.2y zoom behaviour unchanged
- See FIX2_NOTES.md
```

Do not commit until the user says yes. If the wear-test fails, leave the tree
dirty, write up what you learned, and report back rather than iterating blindly.
