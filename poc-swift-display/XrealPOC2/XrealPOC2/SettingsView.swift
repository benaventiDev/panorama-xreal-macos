//
//  SettingsView.swift
//  XrealPOC2
//
//  POC 4J-3b (Task 1) — the tabbed Settings window (design reference §B3):
//  Displays · Layouts · Tracking & Behavior · About & Quality. Every control
//  live-applies through SettingsModel → AppCommands (no OK/Apply). Split into
//  small per-tab subviews so the SwiftUI type-checker stays fast.

import SwiftUI
import Combine

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView {
            DisplaysTab(model: model)
                .tabItem { Label("Displays", systemImage: "display") }
            LayoutsTab(model: model)
                .tabItem { Label("Layouts", systemImage: "square.grid.2x2") }
            TrackingTab(model: model)
                .tabItem { Label("Tracking", systemImage: "gyroscope") }
            AboutTab(model: model)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 520)
        // Keep status + render FPS live while the window is open. Only the
        // volatile status is refreshed on the timer — reassigning the monitor /
        // source arrays here dismissed open pop-up pickers mid-selection.
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            model.reloadStatus()
        }
    }
}

// MARK: - Displays

private struct DisplaysTab: View {
    @ObservedObject var model: SettingsModel

    /// The 1.0× reference wall depth (matches Renderer.referenceDepthMeters).
    static let referenceDepth: Float = 2.0

    var body: some View {
        Form {
            // BETA 5.2a — global apparent-size mode for the per-monitor distance
            // control. On (default): pushing a monitor farther keeps its apparent
            // size (it just gains depth). Off: farther shrinks it (raw depth).
            Section("Distance") {
                Toggle("Keep apparent size when changing distance", isOn: Binding(
                    get: { model.distanceKeepsApparentSize },
                    set: { model.setDistanceKeepsApparentSize($0) }))
                Text("On: farther/closer changes depth + parallax but not apparent size. Off: farther shrinks, closer grows (raw depth). ⌘⌥, = closer, ⌘⌥. = farther (⇧ = shrink).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !model.attached {
                Section {
                    Label("Glasses not connected — changes apply once connected.",
                          systemImage: "eyeglasses")
                        .foregroundStyle(.secondary)
                }
            }
            // POC 4J-3f — how a resolution change applies while live. A Menu of
            // Buttons (not a Picker) — Button actions fire reliably in the AR-hosted
            // window where the Picker's selection binding doesn't (4J-3c finding).
            Section("Resolution changes") {
                Menu {
                    ForEach(AppDelegate.ResolutionApplyMode.allCases, id: \.self) { mode in
                        Button(mode.label) { model.setResolutionApplyMode(mode) }
                    }
                } label: {
                    Text("Apply: \(model.resolutionApplyMode.label)")
                }
                Text("Live (B) rebuilds just the changed monitor behind a black cover. Full rebuild (A) reconnects the whole mirror path (~15 s, shows the desktop). On-reconnect saves now and applies on replug/relaunch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.monitors) { m in
                Section("Monitor \(m.index)") {
                    Toggle("Enabled", isOn: Binding(
                        get: { m.enabled },
                        set: { model.setEnabled(index: m.index, $0) }))
                        .disabled(!canToggle(m))

                    if m.enabled {
                        // POC 4J-3c: a Menu of Buttons (not a Picker) — Button
                        // actions fire reliably on click; the Picker's selection
                        // binding never invoked its setter in the AR-hosted window
                        // (wear-test 2026-07-09), so the source never changed.
                        Menu {
                            Button("Extended desktop (own)") {
                                model.setSource(index: m.index, .own)
                            }
                            ForEach(model.mirrorSources) { opt in
                                Button("Mirror: \(opt.name)") {
                                    model.setSource(index: m.index, .mirror(opt.fingerprint))
                                }
                            }
                        } label: {
                            Text("Source: \(sourceLabel(m))")
                        }
                        .disabled(!model.attached)
                        Text("Mirror shows another display's live content on this monitor.")
                            .font(.caption).foregroundStyle(.secondary)

                        Picker("Resolution", selection: Binding(
                            get: { resIndex(m) },
                            set: { idx in
                                let r = model.curatedResolutions[idx]
                                model.setResolution(index: m.index, width: r.width, height: r.height)
                            })) {
                            ForEach(model.curatedResolutions.indices, id: \.self) { i in
                                Text(model.curatedResolutions[i].label).tag(i)
                            }
                        }
                        Text("Changing resolution briefly rebuilds the display.")
                            .font(.caption).foregroundStyle(.secondary)

                        Stepper(value: Binding(
                            get: { Double(m.scale) },
                            set: { model.setScale(index: m.index, Float($0)) }),
                            in: 0.25...10, step: 0.1) {
                            Text(String(format: "Size: %.2f×", m.scale))
                        }

                        // BETA 5.2a — DISTANCE (depth). Expressed in × the reference
                        // (2.0 m) wall depth; 0.5×…3× (1.0–6.0 m). ⌘⌥, / ⌘⌥. are the
                        // hotkey equivalents. Whether farther keeps apparent size or
                        // shrinks follows the global toggle below.
                        HStack {
                            Stepper(value: Binding(
                                get: { Double(m.depthMeters / DisplaysTab.referenceDepth) },
                                set: { model.setDepth(index: m.index,
                                                      meters: Float($0) * DisplaysTab.referenceDepth) }),
                                in: 0.5...3.0, step: 0.1) {
                                Text(String(format: "Distance: %.1f× (%.1f m)",
                                            m.depthMeters / DisplaysTab.referenceDepth, m.depthMeters))
                            }
                            Button("Reset") { model.resetDepth(index: m.index) }
                                .disabled(abs(m.depthMeters - DisplaysTab.referenceDepth) < 0.01)
                        }

                        Stepper(value: Binding(
                            get: { Double(m.x) },
                            set: { model.setX(index: m.index, Float($0)) }),
                            in: -3...3, step: 0.05) {
                            Text(String(format: "Position X: %+.2f m", m.x))
                        }
                        Stepper(value: Binding(
                            get: { Double(m.y) },
                            set: { model.setY(index: m.index, Float($0)) }),
                            in: -2...2, step: 0.05) {
                            Text(String(format: "Position Y: %+.2f m", m.y))
                        }

                        // POC 4J-3d (Feature A) — cosmetic fine roll (AR tilt about
                        // the panel's own face). ⌘⌥[ / ⌘⌥] are the hotkey equivalents.
                        Stepper(value: Binding(
                            get: { Double(m.rollDegrees) },
                            set: { model.setRoll(index: m.index, Float($0)) }),
                            in: -45...45, step: 1) {
                            Text(String(format: "Roll: %+.0f°", m.rollDegrees))
                        }

                        // POC 4J-3e — panel curvature (0 = flat, the default).
                        // Bends the long axis into a concave cylinder toward you;
                        // slide up/down to increase/decrease.
                        VStack(alignment: .leading) {
                            Text(m.curvature < 0.005 ? "Curve: Flat"
                                 : String(format: "Curve: %.0f%%", m.curvature * 100))
                            Slider(value: Binding(
                                get: { Double(m.curvature) },
                                set: { model.setCurvature(index: m.index, Float($0)) }),
                                in: 0...1)
                        }

                        // POC 4J-3d (Feature B) — 90° portrait orientation. Own
                        // monitors only; a mirror monitor's shape follows the real
                        // display it mirrors.
                        HStack {
                            Button("Reset Roll") { model.resetRoll(index: m.index) }
                                .disabled(m.rollDegrees == 0)
                            Spacer()
                            Button(m.portrait ? "Rotate to Landscape" : "Rotate 90° (Portrait)") {
                                model.setOrientation(index: m.index, portrait: !m.portrait)
                            }
                            .disabled(!model.attached || !m.isOwn)
                        }
                        if !m.isOwn {
                            Text("Rotate is unavailable while mirroring — the shape follows the real display.")
                                .font(.caption).foregroundStyle(.secondary)
                        }

                        HStack {
                            Button("Recenter") { model.recenter(index: m.index) }
                            Button("Identify") { model.identify() }
                        }
                        .disabled(!model.attached)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Only the tail-most boundary is interactive (no gaps), matching the menu.
    private func canToggle(_ m: AppDelegate.MonitorSettings) -> Bool {
        if m.enabled { return m.isTail && m.index > 1 } // only tail removable, never < 1
        return m.canEnable && model.attached            // only next slot addable
    }

    private func resIndex(_ m: AppDelegate.MonitorSettings) -> Int {
        model.curatedResolutions.firstIndex {
            $0.width == m.widthPoints && $0.height == m.heightPoints
        } ?? 0
    }

    /// Human-readable current source for the Menu label. A saved mirror whose
    /// display isn't currently online shows as "own".
    private func sourceLabel(_ m: AppDelegate.MonitorSettings) -> String {
        guard let fp = m.mirrorFingerprint,
              let opt = model.mirrorSources.first(where: { $0.fingerprint == fp })
        else { return "Extended desktop (own)" }
        return "Mirror: \(opt.name)"
    }
}

// MARK: - Layouts

private struct LayoutsTab: View {
    @ObservedObject var model: SettingsModel
    @State private var showSave = false
    @State private var showRename = false
    @State private var draftName = ""
    @State private var renameID: UUID?

    var body: some View {
        Form {
            Section {
                Toggle("Restore last layout on connect", isOn: Binding(
                    get: { model.restoreOnConnect },
                    set: { model.setRestoreOnConnect($0) }))
                Text("The last arrangement is remembered automatically. Layouts below are named snapshots you can switch between.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Saved Layouts") {
                if model.layouts.isEmpty {
                    Text("No saved layouts yet.").foregroundStyle(.secondary)
                }
                ForEach(model.layouts) { row in
                    HStack {
                        Text(row.name)
                        Spacer()
                        Button("Apply") { model.applyLayout(id: row.id) }
                        Button {
                            renameID = row.id; draftName = row.name; showRename = true
                        } label: { Image(systemName: "pencil") }
                        Button(role: .destructive) {
                            model.deleteLayout(id: row.id)
                        } label: { Image(systemName: "trash") }
                    }
                }
                Button("Save Current as Layout…") { draftName = ""; showSave = true }
                    .disabled(!model.canSaveLayout)
                Text("Saves AR placement + macOS monitor order. Up to 5 slots.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .alert("Save Layout", isPresented: $showSave) {
            TextField("Name", text: $draftName)
            Button("Save") { model.saveLayout(name: draftName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Layout", isPresented: $showRename) {
            TextField("Name", text: $draftName)
            Button("Rename") { if let id = renameID { model.renameLayout(id: id, to: draftName) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Tracking & Behavior

private struct TrackingTab: View {
    @ObservedObject var model: SettingsModel

    private let hotkeys: [(String, String)] = [
        ("⌘⌥R", "Recenter the whole wall"),
        ("⌘⌥M", "Toggle Move Mode"),
        ("⌘⌥B", "Toggle billboard mode"),
        ("⌘⌥I", "Identify monitors"),
        ("⌘⌥1/2/3", "Select monitor"),
        ("⌘⌥ arrows", "Nudge selected monitor (⇧ = coarse)"),
        ("⌘⌥ = / −", "Resize selected monitor"),
        ("⌘⌥ [ / ]", "Roll selected monitor (⇧ = coarse)"),
        ("⌘⌥ , / .", "Move selected monitor closer / farther (⇧ = shrink)"),
        ("⌘⌥Z (hold)", "Gaze Zoom the monitor you're looking at"),
        ("⌥ + pinch", "Gaze Zoom via trackpad (⌥ keeps plain pinch free)"),
        ("⌘⌥X", "Release Gaze Zoom"),
    ]

    var body: some View {
        Form {
            Section("Billboard Mode") {
                Picker("Follow head", selection: Binding(
                    get: { model.billboardFull },
                    set: { model.setBillboardFull($0) })) {
                    Text("Yaw only (wall-mounted)").tag(false)
                    Text("Full (faces you)").tag(true)
                }
                .pickerStyle(.radioGroup)
            }

            Section("Recenter") {
                Button("Recenter Wall Now") { model.recenterWall() }
                    .disabled(!model.attached)
            }

            Section("Move Mode") {
                VStack(alignment: .leading) {
                    Text(String(format: "Mouse sensitivity: %.4f m/point", model.moveSensitivity))
                    Slider(value: Binding(
                        get: { Double(model.moveSensitivity) },
                        set: { model.setMoveSensitivity(Float($0)) }),
                        in: 0.0005...0.005)
                }
            }

            Section("Gaze Zoom") {
                Picker("Feel", selection: Binding(
                    get: { model.gazeZoomMode },
                    set: { model.setGazeZoomMode($0) })) {
                    ForEach(Renderer.GazeZoomMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                Text("Look at a monitor, then hold ⌥ and pinch-open on the trackpad (or hold ⌘⌥Z) "
                     + "to pull it closer. ⌘⌥X springs it back to normal. The ⌥ modifier keeps "
                     + "plain pinches free for your other apps. Analog holds the zoom where you "
                     + "stop; the Fixed feels spring back when you let go.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }))
            }

            Section("Keyboard Shortcuts") {
                ForEach(hotkeys, id: \.0) { hk in
                    HStack {
                        Text(hk.0).font(.system(.body, design: .monospaced))
                        Spacer()
                        Text(hk.1).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About & Quality

private struct AboutTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: model.appVersion)
                LabeledContent("Glasses", value: model.statusText)
                LabeledContent("Render",
                               value: model.attached ? String(format: "%.0f fps", model.renderFPS) : "—")
            }
            Section("Diagnostics") {
                Picker("Log Level", selection: Binding(
                    get: { model.logLevel },
                    set: { model.setLogLevel($0) })) {
                    ForEach(LogLevel.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                Text("Verbosity for the log file and Console.app. Debug is everything " +
                     "(per-frame draw/capture/IMU); Info is the default day-to-day level. " +
                     "The choice persists across launches.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reveal Log in Finder") { model.revealLog() }
                Text("Timestamped log (topology / mirror / capture / attach / tracking / " +
                     "config / system) is written to \(model.logPath).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Setup") {
                Button("Run Setup Again…") { model.runSetupAgain() }
            }
        }
        .formStyle(.grouped)
    }
}
