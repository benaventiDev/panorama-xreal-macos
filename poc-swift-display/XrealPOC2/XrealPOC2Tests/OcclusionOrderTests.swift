//
//  OcclusionOrderTests.swift
//  XrealPOC2Tests
//
//  FIX-2 (2026-07-25) regression guard for the occlusion draw order.
//
//  The renderer has NO depth buffer, so paint order IS occlusion: the draw loop
//  sorts monitors FAR→NEAR and the last one painted sits on top. This has now
//  needed fixing twice (Beta 5.2a, then this fix after Beta 5.2y gaze zoom made
//  the sort key diverge from the drawn depth). These tests pin the pure ordering
//  function `Renderer.occlusionSorted` — the exact comparator `draw()` uses — so a
//  third regression fails here instead of only on the glasses.
//

import Testing
import simd
@testable import Panorama   // app module was renamed XrealPOC2 → Panorama (4J-4 packaging)

private struct Mon {
    let index: Int
    let effZ: Float   // effective DRAWN depth = worldPosition.z · zoomDepthFactor
    let tick: Int     // lastSelectedTick
}

private let eps: Float = 1e-3

/// Convenience: run the real ordering function over `Mon` fixtures, returning the
/// resulting monitor indices far→near (last index paints on top).
private func order(_ mons: [Mon]) -> [Int] {
    Renderer.occlusionSorted(mons, epsilon: eps,
                             effectiveZ: { $0.effZ }, tick: { $0.tick }).map { $0.index }
}

struct OcclusionOrderTests {

    // The core bug: a NEARER monitor must paint on top (come last), regardless of
    // input order. z is negative (−metres); nearer = less-negative = greater.
    @Test func nearerMonitorPaintsOnTop() {
        // Monitor 1 near (−1 m), monitor 2 far (−2 m).
        #expect(order([Mon(index: 1, effZ: -1, tick: 0),
                       Mon(index: 2, effZ: -2, tick: 0)]) == [2, 1])
        // Input order must not matter.
        #expect(order([Mon(index: 2, effZ: -2, tick: 0),
                       Mon(index: 1, effZ: -1, tick: 0)]) == [2, 1])
    }

    // Pulling a monitor closer (its effZ rises toward 0) brings it to the front —
    // the reported FIX-2 symptom, at the ordering level.
    @Test func pullingCloserBringsToFront() {
        // Both start equal at −2 m; monitor 2 selected last so it's on top.
        var mons = [Mon(index: 1, effZ: -2, tick: 1),
                    Mon(index: 2, effZ: -2, tick: 2)]
        #expect(order(mons) == [1, 2])
        // Pull monitor 1 closer to −1 m: it must now be on top despite the older tick.
        mons[0] = Mon(index: 1, effZ: -1, tick: 1)
        #expect(order(mons) == [2, 1])
    }

    // The regression's actual mechanism: the SORT KEY is the effective (zoom-
    // adjusted) depth, so a held gaze zoom that dollies a monitor nearer also
    // moves it up the paint order. Stored depths are equal; only effZ differs.
    @Test func heldZoomUsesRenderedDepthNotStored() {
        // Both stored at −2 m. Monitor 1 is zoom-held to 0.45× depth → effZ −0.9
        // (nearer). It must paint on top even though its stored z equals monitor 2.
        #expect(order([Mon(index: 1, effZ: -2 * 0.45, tick: 0),
                       Mon(index: 2, effZ: -2,        tick: 0)]) == [2, 1])
    }

    // Equal distance → most-recently-selected (higher tick) on top. The raw float
    // `!=` compare almost never tied, so this tie-break used never to fire; the
    // epsilon makes "equal" mean equal.
    @Test func equalDepthBreaksBySelectionTick() {
        #expect(order([Mon(index: 1, effZ: -2, tick: 5),
                       Mon(index: 2, effZ: -2, tick: 9)]) == [1, 2])
        // Float-noise-equal depths (< epsilon apart) still count as equal → tick wins,
        // NOT the sub-millimetre z difference.
        #expect(order([Mon(index: 1, effZ: -2.0,      tick: 9),
                       Mon(index: 2, effZ: -2.0 + 5e-4, tick: 3)]) == [2, 1])
    }

    // Depths that genuinely differ (≥ one 0.15 m distance step) sort by depth, and
    // the tick is ignored.
    @Test func distinctDepthsIgnoreTick() {
        #expect(order([Mon(index: 1, effZ: -1.85, tick: 0),   // one step nearer than −2
                       Mon(index: 2, effZ: -2.0,  tick: 999)]) == [2, 1])
    }

    // Three monitors resolve strictly nearest-last.
    @Test func threeMonitorsOrderFarToNear() {
        #expect(order([Mon(index: 3, effZ: -0.5, tick: 0),
                       Mon(index: 1, effZ: -3.0, tick: 0),
                       Mon(index: 2, effZ: -1.5, tick: 0)]) == [1, 2, 3])
    }
}
