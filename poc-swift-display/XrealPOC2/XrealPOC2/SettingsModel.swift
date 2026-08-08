//
//  SettingsModel.swift
//  XrealPOC2
//
//  POC 4J-3b (Task 1) — the bridge between the SwiftUI Settings window and the
//  app. It holds NO logic: every control calls an AppCommands / AppDelegate verb
//  (the same command layer the hotkeys and menu bar use), which persists through
//  the existing stores, then `reload()` refreshes the published mirror from live
//  state. Settings live-apply — there is no OK/Apply button.

import SwiftUI
import Combine

@MainActor
final class SettingsModel: ObservableObject {

    struct LayoutRow: Identifiable { let id: UUID; var name: String }

    // Published mirror of AppDelegate.settingsSnapshot.
    @Published private(set) var monitors: [AppDelegate.MonitorSettings] = []
    @Published private(set) var maxMonitors = 3
    @Published private(set) var attached = false
    @Published private(set) var billboardFull = false
    @Published private(set) var restoreOnConnect = true
    @Published private(set) var resolutionApplyMode: AppDelegate.ResolutionApplyMode = .fullRebuild
    @Published private(set) var launchAtLogin = false
    @Published private(set) var moveSensitivity: Float = 0.0016
    // BETA 5.2a — global apparent-size mode for the distance control (default off:
    // natural pure depth — closer bigger, farther smaller).
    @Published private(set) var distanceKeepsApparentSize = false
    // BETA 5.2y — gaze-zoom feel (analog / fixed-hold / fixed-toggle).
    @Published private(set) var gazeZoomMode: Renderer.GazeZoomMode = .analog
    @Published private(set) var statusText = ""
    @Published private(set) var appVersion = ""
    @Published private(set) var logPath = ""
    // Beta 5.0a — runtime log verbosity (About tab picker).
    @Published private(set) var logLevel: LogLevel = .info
    @Published private(set) var renderFPS: Double = 0
    @Published private(set) var layouts: [LayoutRow] = []
    // POC 4J-3c — the REAL displays a monitor may mirror (own is offered by the UI).
    @Published private(set) var mirrorSources: [AppDelegate.MirrorSourceOption] = []

    private weak var app: AppDelegate?
    private let commands: AppCommands

    var curatedResolutions: [(label: String, width: Int, height: Int)] {
        AppDelegate.curatedResolutions
    }
    var canSaveLayout: Bool { app?.canSaveLayout ?? false }

    init(app: AppDelegate, commands: AppCommands) {
        self.app = app
        self.commands = commands
        reload()
    }

    /// Re-read everything from live state. Cheap; called after every change and
    /// whenever the window is (re)shown.
    func reload() {
        guard let s = app?.settingsSnapshot else { return }
        monitors = s.monitors
        maxMonitors = s.maxMonitors
        attached = s.attached
        billboardFull = s.billboardFull
        restoreOnConnect = s.restoreOnConnect
        resolutionApplyMode = s.resolutionApplyMode
        launchAtLogin = s.launchAtLogin
        moveSensitivity = s.moveSensitivity
        distanceKeepsApparentSize = s.distanceKeepsApparentSize
        gazeZoomMode = s.gazeZoomMode
        statusText = s.statusText
        appVersion = s.appVersion
        logPath = s.logPath
        logLevel = s.logLevel
        renderFPS = s.renderFPS
        layouts = s.layouts.map { LayoutRow(id: $0.id, name: $0.name) }
        mirrorSources = s.mirrorSources
    }

    /// POC 4J-3c — refresh ONLY the volatile status fields. The 1 s Settings timer
    /// calls this instead of `reload()` so it doesn't reassign the `monitors` /
    /// `mirrorSources` arrays the pickers are bound to — reassigning them mid-
    /// interaction dismissed the open pop-up before a selection could commit
    /// (mirror source picker never fired, wear-test 2026-07-09). Full `reload()`
    /// still runs after every explicit user action.
    func reloadStatus() {
        guard let s = app?.settingsSnapshot else { return }
        attached = s.attached
        statusText = s.statusText
        renderFPS = s.renderFPS
    }

    // MARK: - Displays tab

    func setEnabled(index: Int, _ on: Bool) {
        app?.setMonitorCount(on ? index : index - 1)
        reload()
    }
    func setResolution(index: Int, width: Int, height: Int) {
        commands.setResolution(index: index, width: width, height: height)
        reload()
    }
    /// POC 4J-3f — how a resolution change applies while the glasses are live
    /// (Live-B / Full-rebuild-A / on-reconnect). Compared on-device this session.
    func setResolutionApplyMode(_ mode: AppDelegate.ResolutionApplyMode) {
        app?.resolutionApplyMode = mode
        resolutionApplyMode = mode
    }
    func setX(index: Int, _ x: Float) {
        let y = monitors.first { $0.index == index }?.y ?? 0
        commands.setPosition(index: index, x: x, y: y)
        reload()
    }
    func setY(index: Int, _ y: Float) {
        let x = monitors.first { $0.index == index }?.x ?? 0
        commands.setPosition(index: index, x: x, y: y)
        reload()
    }
    func setScale(index: Int, _ scale: Float) {
        commands.setScale(index: index, scale)
        reload()
    }
    // BETA 5.2a — per-monitor distance + the global apparent-size mode.
    func setDepth(index: Int, meters: Float) {
        commands.setMonitorDepth(index: index, meters: meters)
        reload()
    }
    func resetDepth(index: Int) {
        commands.resetMonitorDepth(index: index)
        reload()
    }
    func setDistanceKeepsApparentSize(_ on: Bool) {
        commands.setDistanceKeepsApparentSize(on)
        reload()
    }
    /// BETA 5.2y — pick the gaze-zoom feel.
    func setGazeZoomMode(_ mode: Renderer.GazeZoomMode) {
        commands.setGazeZoomMode(mode)
        gazeZoomMode = mode
    }
    func setSource(index: Int, _ source: MonitorSource) {
        commands.setMonitorSource(index: index, source)
        reload()
    }
    func setRoll(index: Int, _ degrees: Float) {
        commands.setMonitorRoll(index: index, degrees: degrees)
        reload()
    }
    func resetRoll(index: Int) {
        commands.resetMonitorRoll(index: index)
        reload()
    }
    func setOrientation(index: Int, portrait: Bool) {
        commands.setMonitorOrientation(index: index, portrait: portrait)
        reload()
    }
    func setCurvature(index: Int, _ curvature: Float) {
        commands.setMonitorCurvature(index: index, curvature)
        reload()
    }
    func recenter(index: Int) {
        commands.recenterMonitor(index: index)
        reload()
    }
    func identify() { commands.identifyMonitors() }

    // MARK: - Tracking & Behavior tab

    func setBillboardFull(_ full: Bool) {
        if full != billboardFull { commands.toggleBillboard() }
        reload()
    }
    func recenterWall() { commands.recenterWall() }
    func setLaunchAtLogin(_ on: Bool) {
        app?.launchAtLogin = on
        reload()
    }
    func setMoveSensitivity(_ v: Float) {
        app?.moveModeSensitivity = v
        moveSensitivity = v
    }

    // MARK: - Layouts tab

    func setRestoreOnConnect(_ on: Bool) {
        app?.restoreOnConnect = on
        restoreOnConnect = on
    }
    func saveLayout(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        commands.saveCurrentLayout(name: trimmed.isEmpty ? "Layout \(layouts.count + 1)" : trimmed)
        reload()
    }
    func applyLayout(id: UUID) { commands.applyLayout(id: id); reload() }
    func renameLayout(id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        commands.renameLayout(id: id, to: trimmed)
        reload()
    }
    func deleteLayout(id: UUID) { commands.deleteLayout(id: id); reload() }

    // MARK: - About & Quality tab

    func revealLog() { app?.revealLogFile() }
    func runSetupAgain() { app?.runSetupAgain() }
    /// Beta 5.0a — change runtime log verbosity; persists + applies immediately.
    func setLogLevel(_ level: LogLevel) {
        app?.logLevel = level
        logLevel = level
    }
}
