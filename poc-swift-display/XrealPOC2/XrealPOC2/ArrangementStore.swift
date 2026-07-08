//
//  ArrangementStore.swift
//  XrealPOC2
//
//  POC 4J-2 — arrangement memory (headline requirement). Persists the
//  multi-monitor layout to a human-readable JSON file so a quit/relaunch (or
//  unplug/replug) restores every virtual monitor exactly where the user left
//  it — position, size, and the global settings — with zero manual
//  rearranging. Direct user ask from the 4J planning: "Id really like that
//  the monitor arrangement has memory, cuz before I had to rearrange the
//  monitors every time."
//
//  The macOS side of the arrangement (which physical rects the OS assigns the
//  virtual displays) is handled by the fixed per-display identities + the
//  FIX-1 guardian (probe 9). THIS file handles the WORLD side: where each
//  monitor floats in the 3D scene, how big it is, and the billboard mode.
//
//  File: ~/Library/Application Support/<bundleID>/arrangement.json
//  Missing or corrupt → nil (caller falls back to a computed default layout);
//  never a crash. Saves are debounced (0.4 s) so a burst of nudges collapses
//  into a single write; flush() forces an immediate write at teardown/quit.
//

import Foundation

/// One virtual monitor's persisted state. `serial`/`widthPoints`/
/// `heightPoints` are the display's identity + resolution (so a future
/// version could restore a different per-monitor size); `x`/`y`/`z`/`scale`
/// are the world-space placement the renderer applies.
struct MonitorConfig: Codable {
    var index: Int          // 1-based, matches "Xreal Monitor <index>"
    var serial: UInt32      // the display's fixed serial (identity)
    var widthPoints: Int
    var heightPoints: Int
    var x: Float
    var y: Float
    var z: Float
    var scale: Float
}

/// The whole saved layout. `version` guards future format changes;
/// `monitorCount` is authoritative for how many virtual monitors to bring up
/// on the next launch (so dropping from 3→2 monitors is remembered too).
struct Arrangement: Codable {
    var version: Int
    var monitorCount: Int
    var billboardYawOnly: Bool
    var monitors: [MonitorConfig]

    static let currentVersion = 1
}

final class ArrangementStore {

    private let fileURL: URL?
    private let ioQueue = DispatchQueue(label: "poc.arrangement.io", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private let debounceInterval: TimeInterval = 0.4

    init() {
        let fm = FileManager.default
        let bundleID = Bundle.main.bundleIdentifier ?? "XrealPOC2"
        if let appSupport = try? fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ) {
            let dir = appSupport.appendingPathComponent(bundleID, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("arrangement.json")
        } else {
            fileURL = nil
        }
        poc4jLog("config", "arrangement store path = \(fileURL?.path ?? "(unavailable)")")
    }

    /// Load the saved arrangement. Returns nil (after logging) on a missing or
    /// unreadable/corrupt file so the caller can fall back to defaults.
    func load() -> Arrangement? {
        guard let fileURL else { return nil }
        guard let data = try? Data(contentsOf: fileURL) else {
            poc4jLog("config", "no saved arrangement — using defaults")
            return nil
        }
        do {
            let arrangement = try JSONDecoder().decode(Arrangement.self, from: data)
            poc4jLog("config", "loaded arrangement: count=\(arrangement.monitorCount) " +
                "billboardYawOnly=\(arrangement.billboardYawOnly) " +
                "monitors=\(arrangement.monitors.map { "#\($0.index)@(\($0.x),\($0.y),\($0.z))×\($0.scale)" })")
            return arrangement
        } catch {
            poc4jLog("config", "*** arrangement file CORRUPT (\(error)) — ignoring, using defaults ***")
            return nil
        }
    }

    /// Debounced save. Repeated calls within `debounceInterval` collapse into
    /// one write. Safe to call from the main thread on every nudge/resize.
    func save(_ arrangement: Arrangement) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.writeNow(arrangement)
        }
        pendingSave = work
        ioQueue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    /// Force an immediate synchronous write (teardown/quit) so the last change
    /// can't be lost to a pending debounce timer.
    func flush(_ arrangement: Arrangement) {
        pendingSave?.cancel()
        pendingSave = nil
        writeNow(arrangement)
    }

    private func writeNow(_ arrangement: Arrangement) {
        guard let fileURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(arrangement)
            try data.write(to: fileURL, options: .atomic)
            poc4jLog("config", "saved arrangement (count=\(arrangement.monitorCount))")
        } catch {
            poc4jLog("config", "*** arrangement SAVE FAILED: \(error) ***")
        }
    }
}
