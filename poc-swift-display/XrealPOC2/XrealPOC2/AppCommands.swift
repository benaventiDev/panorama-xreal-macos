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
    // BETA 5.2a — per-monitor DISTANCE steps. `depthStepMeters` is one ⌘⌥,/. (or
    // Move-Mode ⇧=/-) press; `depthScrollGain` converts a Shift+scroll tick to metres.
    private let depthStepMeters: Float = 0.15
    private let depthScrollGain: Float = 0.05
    private let scaleUpFactor: Float = 1.1
    private let scaleDownFactor: Float = 0.9
    private let ipdStepMeters: Float = 0.001      // debug-only ([/])
    // POC 4J-3d (Feature A) — fine roll steps (⌘⌥[ / ⌘⌥], ⇧ = coarse).
    private let fineRollDegrees: Float = 1.0
    private let coarseRollDegrees: Float = 5.0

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

    // MARK: - BETA 5.2a per-monitor distance (depth)

    /// Whether THIS distance change should keep apparent size: the global default
    /// (`distanceKeepsApparentSize`) flipped by the per-press pure-depth modifier.
    private func keepApparent(pure: Bool) -> Bool {
        (renderer?.distanceKeepsApparentSize ?? false) != pure
    }

    /// Discrete distance change of the selected monitor (⌘⌥, closer / ⌘⌥. farther,
    /// and the in-app , / . keys). `pure` (⇧) = raw depth (shrink) vs the default
    /// keep-apparent-size dolly.
    func changeDepth(farther: Bool, pure: Bool) {
        let step = (farther ? 1 : -1) * depthStepMeters
        renderer?.changeSelectedDepth(byMeters: step, keepApparentSize: keepApparent(pure: pure))
    }

    /// Continuous distance change (Move Mode Shift+scroll). Positive scroll = farther.
    /// Uses the global apparent-size mode (no per-tick modifier); silent like resize.
    func changeDepthContinuous(_ scrollDelta: Double) {
        let clamped = max(-3.0, min(3.0, scrollDelta))
        renderer?.changeSelectedDepthContinuous(byMeters: Float(clamped) * depthScrollGain,
                                                keepApparentSize: keepApparent(pure: false))
    }

    func resize(up: Bool) {
        renderer?.adjustSelectedScale(by: up ? scaleUpFactor : scaleDownFactor)
    }

    // MARK: - POC 4J-3d roll + orientation

    /// Fine-roll the selected monitor (⌘⌥[ / ⌘⌥]). `dir` is −1 (left) / +1
    /// (right); `coarse` (⇧) picks the 5° step. Cosmetic AR tilt only.
    func rotateMonitor(_ dir: Int, coarse: Bool) {
        let step = coarse ? coarseRollDegrees : fineRollDegrees
        renderer?.rotateSelected(byDegrees: Float(dir) * step)
    }

    /// Set a monitor's absolute roll in degrees (Settings roll stepper).
    func setMonitorRoll(index: Int, degrees: Float) {
        renderer?.setMonitorRoll(index: index, degrees: degrees)
    }

    /// Reset a monitor's roll to 0° (Settings reset control).
    func resetMonitorRoll(index: Int) {
        renderer?.setMonitorRoll(index: index, degrees: 0)
    }

    /// POC 4J-3e — set a monitor's curvature 0…1 (Settings curve slider; 0 = flat).
    func setMonitorCurvature(index: Int, _ curvature: Float) {
        renderer?.setMonitorCurvature(index: index, curvature)
    }

    /// POC 4J-3d (Feature B) — set a monitor's display-level orientation
    /// (landscape ⇔ portrait). Recreates the virtual with swapped dims; own
    /// monitors only (mirror follows the real display). Applied live.
    func setMonitorOrientation(index: Int, portrait: Bool) {
        app?.setMonitorOrientation(index: index, portrait: portrait)
    }

    /// Debug-only IPD adjust ([/]).
    func adjustIPD(closer: Bool) {
        renderer?.adjustIPD(by: closer ? -ipdStepMeters : ipdStepMeters)
    }

    // MARK: - Recenter

    /// The universal action (⌘⌥R, menu "Recenter"): re-anchor the ENTIRE wall as a
    /// rigid group in front of the current head pose, with the SELECTED monitor's
    /// centre landing dead-ahead as the reference point (POC 4J-3c). Every
    /// monitor's relative position, depth, and size is preserved.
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

    /// Identify monitors (⌘⌥I / menu / settings): flash each monitor's number on
    /// it in AR, selected one highlighted, all fading after a few seconds.
    func identifyMonitors() {
        renderer?.identify()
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

    // MARK: - POC 4J-3b Settings (absolute placement, driven by steppers)

    /// Set a monitor's absolute on-wall position (Settings X/Y steppers).
    func setPosition(index: Int, x: Float, y: Float) {
        renderer?.setMonitorPosition(index: index, x: x, y: y)
    }

    /// Set a monitor's absolute scale (Settings size stepper).
    func setScale(index: Int, _ scale: Float) {
        renderer?.setMonitorScale(index: index, scale)
    }

    /// BETA 5.2a — Settings: set a monitor's ABSOLUTE distance (metres) / reset to
    /// the reference depth. Both use the global apparent-size mode.
    func setMonitorDepth(index: Int, meters: Float) {
        renderer?.setMonitorDepth(index: index, meters: meters, keepApparentSize: keepApparent(pure: false))
    }
    func resetMonitorDepth(index: Int) {
        renderer?.resetMonitorDepth(index: index, keepApparentSize: keepApparent(pure: false))
    }
    /// BETA 5.2a — Settings: the global "keep apparent size when changing distance".
    func setDistanceKeepsApparentSize(_ on: Bool) {
        renderer?.setDistanceKeepsApparentSize(on)
    }

    /// BETA 5.2y — Settings: the gaze-zoom feel. Persists (via AppDelegate) and
    /// pushes to the live renderer.
    func setGazeZoomMode(_ mode: Renderer.GazeZoomMode) {
        app?.gazeZoomMode = mode
    }

    /// Set a monitor's resolution preset; applied per `resolutionApplyMode`
    /// (POC 4J-3f: live-surgical / full-rebuild / on-reconnect).
    func setResolution(index: Int, width: Int, height: Int) {
        app?.setMonitorResolution(index: index, width: width, height: height)
    }

    /// POC 4J-3c — set a monitor's capture SOURCE: `.own` (its extended-desktop
    /// virtual) or `.mirror` (a real display's live content). Applied live.
    func setMonitorSource(index: Int, _ source: MonitorSource) {
        app?.setMonitorSource(index: index, source)
    }

    /// Recenter a specific monitor (Settings per-row button): select then
    /// front-center it, reusing the select+R path.
    func recenterMonitor(index: Int) {
        renderer?.selectMonitor(index)
        renderer?.recenterSelectedMonitor()
    }

    // MARK: - POC 4J-3b layout slots

    func saveCurrentLayout(name: String) { app?.saveCurrentLayout(name: name) }
    func applyLayout(id: UUID) { app?.applyLayout(id: id) }
    func renameLayout(id: UUID, to name: String) { app?.renameLayout(id: id, to: name) }
    func deleteLayout(id: UUID) { app?.deleteLayout(id: id) }

    // MARK: - App

    /// POC 4J-3c — manually re-assert the stereo render window to the front of the
    /// compositor (recovers from a Mission Control / show-desktop gesture that left
    /// the compositor's bare desktop showing in the glasses).
    func fixDisplay() {
        app?.reassertRenderWindow()
    }

    func quit() {
        NSApp.terminate(nil)
    }
}
