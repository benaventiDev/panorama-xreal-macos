//
//  LayoutStore.swift
//  XrealPOC2
//
//  POC 4J-3b (Task 2) — named layout slots, the Immersed "Screen Configuration
//  Slots" pattern (design reference §A1/§B3). A Layout is a full snapshot of the
//  arrangement — monitor count, per-monitor identity + resolution, AR position/
//  size, and the macOS desktop origins — so applying one recreates both the AR
//  wall and the System Settings → Displays order. It reuses the existing
//  `Arrangement`/`MonitorConfig` Codable types wholesale.
//
//  Stored alongside arrangement.json at
//  ~/Library/Application Support/<bundleID>/layouts.json. The implicit "last
//  state" memory (arrangement.json) keeps working independently of slots.
//
//  Mirrors ArrangementStore's load/atomic-write pattern (no debounce — layout
//  edits are explicit, infrequent user actions, so every write is immediate).

import Foundation

/// One saved slot. `id` is stable so the menu / settings can reference it across
/// renames; `arrangement` is the captured full layout.
struct Layout: Codable, Identifiable {
    var id: UUID
    var name: String
    var arrangement: Arrangement
}

/// The layouts file. `version` guards future format changes.
struct LayoutsFile: Codable {
    var version: Int
    var layouts: [Layout]
    static let currentVersion = 1
}

final class LayoutStore {

    /// Hobby-app cap consistent with the "3–5 slots" spec.
    static let maxSlots = 5

    private let fileURL: URL?

    init() {
        let fm = FileManager.default
        let bundleID = Bundle.main.bundleIdentifier ?? "XrealPOC2"
        if let appSupport = try? fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ) {
            let dir = appSupport.appendingPathComponent(bundleID, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("layouts.json")
        } else {
            fileURL = nil
        }
        poc4jLog("config", "layout store path = \(fileURL?.path ?? "(unavailable)")")
    }

    /// Load saved layouts. Missing/corrupt → [] (never a crash).
    func load() -> [Layout] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [] }
        do {
            let file = try JSONDecoder().decode(LayoutsFile.self, from: data)
            poc4jLog("config", "loaded \(file.layouts.count) layout(s): \(file.layouts.map(\.name))")
            return file.layouts
        } catch {
            poc4jLog("config", "*** layouts file CORRUPT (\(error)) — ignoring ***")
            return []
        }
    }

    /// Persist the whole slot list (atomic).
    func save(_ layouts: [Layout]) {
        guard let fileURL else { return }
        let file = LayoutsFile(version: LayoutsFile.currentVersion, layouts: layouts)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(file).write(to: fileURL, options: .atomic)
            poc4jLog("config", "saved \(layouts.count) layout(s)")
        } catch {
            poc4jLog("config", "*** layouts SAVE FAILED: \(error) ***")
        }
    }
}
