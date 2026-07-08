//
//  GameViewController.swift
//  XrealPOC2
//

import Cocoa
import MetalKit
import QuartzCore

class GameViewController: NSViewController, MTKViewDelegate {

    var renderer: Renderer!
    var mtkView: MTKView!
    private var eventMonitor: Any?

    // AV-6 — presentation-time measurement (audit improvement 1). We sit
    // between MTKView and Renderer as the delegate (POC 4H pattern) so we
    // can instrument every frame without touching Renderer.swift. Two
    // collectors run side by side over the same ~5 s window:
    //
    // 1. Callback cadence (the old POC 4H Phase D collector): timestamps
    //    draw(in:) entry on the CPU. Kept for comparison, but switched
    //    from CFAbsoluteTimeGetCurrent (wall clock) to CACurrentMediaTime
    //    (mach time) so intervals can't be skewed by clock adjustments.
    // 2. Presented intervals: drawable.addPresentedHandler +
    //    drawable.presentedTime — when frames actually reached the glass.
    //
    // The distinction is the point: the reported macOS 26 Tahoe bug can
    // halve effective presentation rate on Apple Silicon while CPU
    // callbacks still tick at ~16.7 ms. Only collector (2) can catch that.
    private var frameIntervals: [Double] = []
    private var lastFrameAt: CFTimeInterval = 0
    private var frameTimingWindowStartedAt: CFTimeInterval = 0
    private let frameTimingWindowSec: Double = 5.0
    private let presentationTiming = PresentationTimingCollector()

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

    // MARK: - MTKViewDelegate (AV-6 timing tap; forwards to renderer)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        renderer?.mtkView(view, drawableSizeWillChange: size)
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        if lastFrameAt > 0 {
            frameIntervals.append(now - lastFrameAt)
        }
        lastFrameAt = now
        if frameTimingWindowStartedAt == 0 {
            frameTimingWindowStartedAt = now
        } else if now - frameTimingWindowStartedAt >= frameTimingWindowSec,
                  !frameIntervals.isEmpty {
            logFrameTimingWindow(callbackIntervals: frameIntervals,
                                 durationSec: now - frameTimingWindowStartedAt)
            frameIntervals.removeAll(keepingCapacity: true)
            frameTimingWindowStartedAt = now
        }
        // AV-6 — register the presented handler BEFORE the renderer encodes
        // and presents this frame's drawable (handlers added after
        // present() are not guaranteed to fire). MTKView hands the renderer
        // this same drawable, so we time exactly the frame being drawn. If
        // the renderer bails before presenting, no handler fires and the
        // frame simply contributes no sample.
        if let drawable = view.currentDrawable {
            presentationTiming.register(on: drawable)
        }
        renderer?.draw(in: view)
    }

    // Nominal vsync period for the glasses (1080p@60 in POC 4H exclusive
    // capture); used for the bucket edges and dropped-frame estimate.
    private static let nominalFrameSec = 1.0 / 60.0

    private func logFrameTimingWindow(callbackIntervals: [Double], durationSec: Double) {
        av6Log("timing", Self.describePresented(presentationTiming.drainWindow(),
                                                durationSec: durationSec))
        av6Log("timing", Self.describeCallbacks(callbackIntervals,
                                                durationSec: durationSec))
    }

    private static func describePresented(_ window: PresentationTimingCollector.Window,
                                          durationSec: Double) -> String {
        let intervals = window.intervals
        guard !intervals.isEmpty else {
            return String(format: "presented: no samples over %.2fs (skipped=%d)",
                          durationSec, window.skippedPresents)
        }
        let sorted = intervals.sorted()
        let count = sorted.count
        let mean = intervals.reduce(0, +) / Double(count)
        let median = sorted[count / 2]
        let p95Index = max(0, min(count - 1, Int((Double(count) * 0.95).rounded(.down))))
        let p95 = sorted[p95Index]
        // Buckets: <21 ms reads as a healthy 60 Hz present, 21–38 ms as a
        // halved ~30 Hz present (the Tahoe-bug signature), the rest as
        // "other". Dropped frames = missed vsync slots implied by each
        // interval (a 33.3 ms interval at 60 Hz means one slot went by
        // with no new frame on the glass).
        var bucket16 = 0, bucket33 = 0, bucketOther = 0
        var droppedFrames = 0
        for interval in intervals {
            if interval < 0.021 {
                bucket16 += 1
            } else if interval < 0.038 {
                bucket33 += 1
            } else {
                bucketOther += 1
            }
            let slots = Int((interval / nominalFrameSec).rounded())
            if slots > 1 {
                droppedFrames += slots - 1
            }
        }
        return String(format: "presented: %d intervals over %.2fs — mean=%.2fms median=%.2fms p95=%.2fms | ~16.7ms:%d ~33ms:%d other:%d | dropped=%d skipped=%d overflow=%d",
                      count, durationSec, mean * 1000, median * 1000, p95 * 1000,
                      bucket16, bucket33, bucketOther,
                      droppedFrames, window.skippedPresents, window.overflow)
    }

    private static func describeCallbacks(_ intervals: [Double], durationSec: Double) -> String {
        let sorted = intervals.sorted()
        let count = sorted.count
        let mean = intervals.reduce(0, +) / Double(count)
        let minV = sorted.first ?? 0
        let maxV = sorted.last ?? 0
        // p99 — pick the value at floor(0.99 * count), clamped.
        let p99Index = max(0, min(count - 1, Int((Double(count) * 0.99).rounded(.down))))
        let p99 = sorted[p99Index]
        return String(format: "callback:  %d frames over %.2fs — mean=%.2fms p99=%.2fms min=%.2fms max=%.2fms (CPU cadence; cannot see late presents)",
                      count, durationSec, mean * 1000, p99 * 1000, minV * 1000, maxV * 1000)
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
        case 123:      // ← — move selected monitor 5 cm left
            renderer.nudgeSelected(by: SIMD3(-0.05, 0, 0))
            return nil
        case 124:      // → — move selected monitor 5 cm right
            renderer.nudgeSelected(by: SIMD3(0.05, 0, 0))
            return nil
        case 125:      // ↓ — move selected monitor 5 cm down
            renderer.nudgeSelected(by: SIMD3(0, -0.05, 0))
            return nil
        case 126:      // ↑ — move selected monitor 5 cm up
            renderer.nudgeSelected(by: SIMD3(0, 0.05, 0))
            return nil
        case 43:       // , — move selected monitor 10 cm farther (debug depth)
            renderer.nudgeSelected(by: SIMD3(0, 0, -0.10))
            return nil
        case 47:       // . — move selected monitor 10 cm closer (debug depth)
            renderer.nudgeSelected(by: SIMD3(0, 0, 0.10))
            return nil
        case 24:       // = — scale selected monitor up (1.1×)
            renderer.adjustSelectedScale(by: 1.1)
            return nil
        case 27:       // - — scale selected monitor down (0.9×)
            renderer.adjustSelectedScale(by: 0.9)
            return nil
        case 18:       // 1 — select monitor 1
            renderer.selectMonitor(1)
            return nil
        case 19:       // 2 — select monitor 2
            renderer.selectMonitor(2)
            return nil
        case 20:       // 3 — select monitor 3
            renderer.selectMonitor(3)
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

// AV-6 — collects intervals between actual glass presentation times
// reported by drawable.presentedTime (mach/host time, same timebase as
// CACurrentMediaTime). record() runs on Core Animation's background
// completion thread while drainWindow() runs on the main thread, so state
// is lock-guarded. The sample store is a preallocated buffer — the
// per-present path does no allocations.
private final class PresentationTimingCollector {

    struct Window {
        let intervals: [Double]
        /// Drawables whose handler fired with presentedTime == 0, i.e. the
        /// system never actually put them on the glass.
        let skippedPresents: Int
        /// Samples discarded because the buffer filled before the window
        /// was drained (should stay 0 at 60 Hz with a 5 s window).
        let overflow: Int
    }

    private let lock = NSLock()
    private var samples: [Double]
    private var sampleCount = 0
    private var overflow = 0
    private var skippedPresents = 0
    private var lastPresentedTime: CFTimeInterval = 0

    init(capacity: Int = 2048) {
        samples = [Double](repeating: 0, count: capacity)
    }

    func register(on drawable: MTLDrawable) {
        drawable.addPresentedHandler { [weak self] presented in
            self?.record(presentedTime: presented.presentedTime)
        }
    }

    private func record(presentedTime: CFTimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard presentedTime > 0 else {
            skippedPresents += 1
            return
        }
        if lastPresentedTime > 0 {
            let interval = presentedTime - lastPresentedTime
            // Handlers should fire in presentation order; guard anyway so
            // an out-of-order callback can't record a negative interval.
            if interval > 0 {
                if sampleCount < samples.count {
                    samples[sampleCount] = interval
                    sampleCount += 1
                } else {
                    overflow += 1
                }
            }
        }
        lastPresentedTime = presentedTime
    }

    func drainWindow() -> Window {
        lock.lock()
        defer { lock.unlock() }
        let window = Window(intervals: Array(samples[0..<sampleCount]),
                            skippedPresents: skippedPresents,
                            overflow: overflow)
        sampleCount = 0
        skippedPresents = 0
        overflow = 0
        return window
    }
}
