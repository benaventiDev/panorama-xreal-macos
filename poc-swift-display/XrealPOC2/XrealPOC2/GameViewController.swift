//
//  GameViewController.swift
//  XrealPOC2
//

import Cocoa
import MetalKit

class GameViewController: NSViewController {

    var renderer: Renderer!
    var mtkView: MTKView!
    private var eventMonitor: Any?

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
        mtkView.delegate = renderer

        setupKeyboardMonitor()
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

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
