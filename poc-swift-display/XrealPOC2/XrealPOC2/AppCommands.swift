//
//  AppCommands.swift
//  XrealPOC2
//
//  POC 4J-3a — the single command layer. Every user-facing action lives here
//  as one method, so all input surfaces are thin dispatchers into it:
//
//    - EventTapController's global hotkeys (⌘⌥…) → AppDelegate.handleGlobalHotkey
//      → these methods.
//    - GameViewController's in-app keyDown monitor (plain keys) → these methods.
//    - The menu-bar menu items (MenuBarController) → these methods.
//
//  There is NO action logic left in any key handler: the step sizes, resize
//  multipliers, min/max, and "which renderer method" decisions all live here,
//  in exactly one place. Renderer-only actions forward straight to the active
//  renderer; actions that touch display topology, mouse capture, or menu state
//  forward to AppDelegate (which owns those).
//
//  This is a refactor of already-working code (POC 4J-2's hotkey handlers) —
//  behavior is intended to be identical, just centralized, PLUS the new 4J-3a
//  actions (wall vs per-monitor recenter, Move Mode, add/remove monitor).

import Cocoa
import simd

@MainActor
final class AppCommands {

    /// Owned by AppDelegate; weak to avoid a retain cycle. All topology / mouse
    /// / menu work is delegated back to it.
    private weak var app: AppDelegate?

    // Tunables that used to be scattered across two key handlers.
    private let fineNudgeMeters: Float = 0.05
    private let coarseNudgeMeters: Float = 0.25
    private let depthNudgeMeters: Float = 0.10   // debug-only (,/.)
    private let scaleUpFactor: Float = 1.1
    private let scaleDownFactor: Float = 0.9
    private let ipdStepMeters: Float = 0.001      // debug-only ([/])

    init(app: AppDelegate) {
        self.app = app
    }

    private var renderer: Renderer? { app?.activeRenderer }

    // MARK: - Selection

    func selectMonitor(_ index: Int) {
        renderer?.selectMonitor(index)
        app?.refreshMenuState()
    }

    // MARK: - On-wall placement (discrete, keyboard)

    /// Nudge the selected monitor along the wall. `dx`/`dy` are unit direction
    /// signs (−1/0/+1); `coarse` picks the larger step (⌘⌥⇧arrow).
    func nudge(dx: Int, dy: Int, coarse: Bool) {
        let step = coarse ? coarseNudgeMeters : fineNudgeMeters
        renderer?.nudgeSelected(by: SIMD3(Float(dx) * step, Float(dy) * step, 0))
    }

    /// Debug-only depth nudge (,/.): +1 farther, −1 closer.
    func nudgeDepth(_ dir: Int) {
        renderer?.nudgeSelected(by: SIMD3(0, 0, Float(dir) * depthNudgeMeters))
    }

    func resize(up: Bool) {
        renderer?.adjustSelectedScale(by: up ? scaleUpFactor : scaleDownFactor)
    }

    /// Debug-only IPD adjust ([/]).
    func adjustIPD(closer: Bool) {
        renderer?.adjustIPD(by: closer ? -ipdStepMeters : ipdStepMeters)
    }

    // MARK: - Recenter

    /// The universal action (⌘⌥R, menu "Recenter"): re-anchor the ENTIRE wall
    /// as a rigid group in front of the current head pose — every monitor's
    /// relative position and size is preserved.
    func recenterWall() {
        renderer?.recenter()
    }

    /// Per-monitor recenter (select + R, AR app focused): bring only the
    /// selected monitor to dead-center of the wall.
    func recenterMonitor() {
        renderer?.recenterSelectedMonitor()
    }

    // MARK: - Modes

    func toggleBillboard() {
        renderer?.toggleBillboardMode()
        app?.refreshMenuState()
    }

    func toggleMoveMode() {
        app?.toggleMoveMode()
    }

    // MARK: - Move Mode continuous input (mouse-captured)

    /// Mouse-drag move of the selected monitor. Metres already resolved by the
    /// caller (AppDelegate maps pointer delta → world metres).
    func moveSelected(dx: Float, dy: Float) {
        renderer?.moveSelected(by: SIMD3(dx, dy, 0))
    }

    /// Scroll-wheel resize of the selected monitor while in Move Mode.
    func resizeSelectedContinuous(_ multiplier: Float) {
        renderer?.scaleSelected(by: multiplier)
    }

    // MARK: - Monitor add / remove (display topology)

    func addMonitor() {
        app?.addMonitor()
    }

    func removeMonitor() {
        app?.removeMonitor()
    }

    /// Menu-slot click: bring the monitor count to exactly `count` (adds or
    /// removes one at a time via the machinery above).
    func setMonitorCount(_ count: Int) {
        app?.setMonitorCount(count)
    }

    // MARK: - App

    func quit() {
        NSApp.terminate(nil)
    }
}
