//
//  GameViewController.swift
//  XrealPOC2
//

import Cocoa
import MetalKit

class GameViewController: NSViewController, MTKViewDelegate {

    var renderer: Renderer!
    var mtkView: MTKView!
    private var eventMonitor: Any?

    // POC 4H Phase D — frame-timing collector. We sit between MTKView and
    // Renderer as the delegate so we can timestamp every draw without
    // touching Renderer.swift. Intervals are rolled up to mean / p99 /
    // min / max over a ~5s window (POC4H[timing] log lines) so the
    // wear-tester can spot the macOS 26 Tahoe presentation-timing bug
    // (POC 4H verification §7.1) — if intervals come out near 33 ms
    // instead of ~16.67 ms, that's the Tahoe OS-level bug, not POC 4H.
    private var frameIntervals: [Double] = []
    private var lastFrameAt: CFAbsoluteTime = 0
    private var frameTimingWindowStartedAt: CFAbsoluteTime = 0
    private let frameTimingWindowSec: Double = 5.0

    override func viewDidLoad() {
        super.viewDidLoad()

        guard let mtkView = self.view as? MTKView else {
            print("View attached to GameViewController is not an MTKView")
            return
        }

        guard let device = MTLCreateSystemDefaultDevice() else {
            print("Metal is not supported on this device")
            return
        }

        mtkView.device = device
        self.mtkView = mtkView

        guard let newRenderer = Renderer(metalKitView: mtkView) else {
            print("Renderer cannot be initialized")
            return
        }

        renderer = newRenderer
        renderer.mtkView(mtkView, drawableSizeWillChange: mtkView.drawableSize)
        // POC 4H — GameViewController is the MTKView delegate so we can
        // timestamp each draw call for Phase D. All delegate methods
        // forward to the renderer unchanged.
        mtkView.delegate = self

        setupKeyboardMonitor()
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    // MARK: - MTKViewDelegate (POC 4H tap; forwards to renderer)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        renderer?.mtkView(view, drawableSizeWillChange: size)
    }

    func draw(in view: MTKView) {
        let now = CFAbsoluteTimeGetCurrent()
        if lastFrameAt > 0 {
            frameIntervals.append(now - lastFrameAt)
        }
        lastFrameAt = now
        if frameTimingWindowStartedAt == 0 {
            frameTimingWindowStartedAt = now
        } else if now - frameTimingWindowStartedAt >= frameTimingWindowSec,
                  !frameIntervals.isEmpty {
            logFrameTimingWindow(intervals: frameIntervals,
                                 durationSec: now - frameTimingWindowStartedAt)
            frameIntervals.removeAll(keepingCapacity: true)
            frameTimingWindowStartedAt = now
        }
        renderer?.draw(in: view)
    }

    private func logFrameTimingWindow(intervals: [Double], durationSec: Double) {
        let sorted = intervals.sorted()
        let count = sorted.count
        let mean = intervals.reduce(0, +) / Double(count)
        let minV = sorted.first ?? 0
        let maxV = sorted.last ?? 0
        // p99 — pick the value at floor(0.99 * count), clamped.
        let p99Index = max(0, min(count - 1, Int((Double(count) * 0.99).rounded(.down))))
        let p99 = sorted[p99Index]
        poc4hLog("timing",
            String(format: "%d frames over %.2fs — mean=%.2fms p99=%.2fms min=%.2fms max=%.2fms (expect ~16.67ms @60Hz)",
                   count, durationSec, mean * 1000, p99 * 1000, minV * 1000, maxV * 1000)
        )
    }

    // MARK: - Keyboard

    private func setupKeyboardMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.contains(.command) {
                return event
            }
            return self?.handleKeyDown(event) ?? event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let renderer = renderer else { return event }

        switch event.keyCode {
        case 33:       // [ — decrease IPD
            renderer.adjustIPD(by: -0.001)
            return nil
        case 30:       // ] — increase IPD
            renderer.adjustIPD(by: 0.001)
            return nil
        case 15:       // R — recenter head tracking
            renderer.recenter()
            return nil
        case 123:      // ← — move quad 5 cm left
            renderer.adjustQuadPosition(by: SIMD3(-0.05, 0, 0))
            return nil
        case 124:      // → — move quad 5 cm right
            renderer.adjustQuadPosition(by: SIMD3(0.05, 0, 0))
            return nil
        case 125:      // ↓ — move quad 5 cm down
            renderer.adjustQuadPosition(by: SIMD3(0, -0.05, 0))
            return nil
        case 126:      // ↑ — move quad 5 cm up
            renderer.adjustQuadPosition(by: SIMD3(0, 0.05, 0))
            return nil
        case 43:       // , — move quad 10 cm farther
            renderer.adjustQuadPosition(by: SIMD3(0, 0, -0.10))
            return nil
        case 47:       // . — move quad 10 cm closer
            renderer.adjustQuadPosition(by: SIMD3(0, 0, 0.10))
            return nil
        case 24:       // = — scale quad up (1.1×, aspect-preserving)
            renderer.adjustQuadScale(by: 1.1)
            return nil
        case 27:       // - — scale quad down (0.9×, aspect-preserving)
            renderer.adjustQuadScale(by: 0.9)
            return nil
        case 11:       // B — toggle full vs yaw-only billboard
            renderer.toggleBillboardMode()
            return nil
        case 53:       // Escape — quit
            NSApp.terminate(nil)
            return nil
        default:
            return event
        }
    }
}
