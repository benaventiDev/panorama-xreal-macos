# POC 4C-background — Clear-color to pure black for see-through AR

## Goal

Change the Metal renderer's clear color from dark gray to pure
black, so the non-rectangle areas of the glasses' display emit
no light. With the Air 2 Pro's optical see-through, black OLED
pixels should let the user see the real world through the lenses,
making the floating rectangle feel like a monitor *in the room*
rather than *on the face*.

## Code change

Single line, in `XrealPOC2/Renderer.swift`:

**Before** (line 88):
```swift
metalKitView.clearColor = MTLClearColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0)
```

**After**:
```swift
metalKitView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
```

That is the only change. The draw path uses
`view.currentRenderPassDescriptor` (Renderer.swift:335), which
inherits the MTKView's clearColor, so no other site needs editing.

Confirmed via `grep clearColor` and `grep RenderPassDescriptor` —
no MTLRenderPassDescriptor is manually constructed with its own
clearColor anywhere in the project.

Compiles clean (no diagnostics from XcodeRefreshCodeIssuesInFile).

## Test results

### Wear-test outcome (recorded after the fact)

The Xcode session implemented the code change but did not drive the
wear-test interactively (same pattern flagged in POC 3B and POC 3C).
The user (Benaventi) performed the wear-test independently and
reported the result back via the planning session:

> "ok it works ... now that I see it it looks awesome."

That confirms Outcome A.

The non-rectangle areas of the glasses' display now emit no light,
the Air 2 Pro's optical see-through passes real-world light through
in those areas, and the floating rectangle appears as a virtual
object suspended in the user's real environment rather than as part
of an opaque head-mounted display. Subjective AR illusion is
working.

No detailed verbatim observations were captured for each numbered
step because the test wasn't session-driven. The headline result
("looks awesome") is sufficient confirmation that the see-through
behavior is operating as the optics suggest it should.

## Outcome

**Outcome A** — pure black background allows the Air 2 Pro's optical
see-through to render the real world visible around the floating
rectangle. The "monitor strapped to the face" feel is gone; the
"monitor floating in the room" AR experience is now real.

## Lens dimming / ambient-light notes

Not separately characterized in this POC. The user did not mention
any heavy lens dimming overriding the see-through transparency, so
either the electrochromic dimming was at a level that allowed the
real world through, or the ambient lighting was bright enough to
dominate any minor dimming attenuation. If a future POC needs full
control over the dimming, the `ar-drivers` C API may expose a HID
command for it — worth investigating only if there's a specific use
case.

## Subjective AR-illusion assessment

The illusion works. Per the user: *"it looks awesome."* This is
the milestone where the project transitions from "math demo with
correct world-lock" to "actual AR experience" — the floating
rectangle is now visually integrated with the user's physical
environment rather than competing with it for visual attention.
