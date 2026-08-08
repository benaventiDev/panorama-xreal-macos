//
//  MenuBarController.swift
//  XrealPOC2
//
//  POC 4J-3a — the menu-bar status item + menu (design reference §B2). Both
//  Immersed and Virtual Desktop are tray/menu-bar-first on the desktop side;
//  this is our equivalent daily surface. The app is LSUIElement (no Dock
//  icon), so this menu is the primary way to see state and drive actions
//  without a window.
//
//  Every menu item dispatches into the single command layer (AppCommands) —
//  the same functions the ⌘⌥ hotkeys and in-app keys call. The menu holds NO
//  action logic. State (glasses attached/detached, monitor count, Move Mode,
//  billboard) is pulled fresh from AppDelegate.menuState on every open
//  (menuNeedsUpdate) and pushed on every state change (refresh()).

import Cocoa

/// Carried on a Source menu item's representedObject so one selector handles
/// every monitor × source combination.
private final class SourceMenuChoice {
    let index: Int
    let source: MonitorSource
    init(index: Int, source: MonitorSource) { self.index = index; self.source = source }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {

    private let statusItem: NSStatusItem
    private let commands: AppCommands
    private weak var app: AppDelegate?

    init(commands: AppCommands, app: AppDelegate) {
        self.commands = commands
        self.app = app
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "eyeglasses",
                                   accessibilityDescription: "Xreal virtual displays")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self          // menuNeedsUpdate rebuilds it before it opens
        statusItem.menu = menu
        refresh()
    }

    // MARK: - State push / pull

    /// Rebuild the menu items + status icon from the current app state.
    func refresh() {
        guard let state = app?.menuState else { return }
        updateIcon(connected: state.glassesConnected)
        rebuildMenu(state)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
    }

    private func updateIcon(connected: Bool) {
        guard let button = statusItem.button else { return }
        // Hollow/dim when the glasses aren't attached, solid when they are.
        button.appearsDisabled = !connected
    }

    // MARK: - Menu build

    private func rebuildMenu(_ state: AppDelegate.MenuState) {
        guard let menu = statusItem.menu else { return }
        menu.removeAllItems()

        // Status line (design §B2: VD Streamer's Computers tab reduced to one).
        let status = NSMenuItem(title: state.statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        menu.addItem(.separator())

        // Virtual monitor slots 1…max (Immersed Add-Screen (+) / VD Add-Remove).
        let header = NSMenuItem(title: "Virtual Monitors", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let mirrorSources = app?.availableMirrorSources() ?? []
        for n in 1...state.maxMonitors {
            if n <= state.monitorCount {
                // Enabled monitor → a submenu: capture Source (own / mirror a real
                // display) + Remove (tail only). POC 4J-3c.
                let parent = NSMenuItem(title: "Monitor \(n)", action: nil, keyEquivalent: "")
                parent.indentationLevel = 1
                parent.state = .on
                let sub = NSMenu()

                let srcHeader = NSMenuItem(title: "Source", action: nil, keyEquivalent: "")
                srcHeader.isEnabled = false
                sub.addItem(srcHeader)

                let current = app?.monitorSource(index: n) ?? .own
                let own = NSMenuItem(title: "Extended desktop (own)",
                                     action: #selector(setSourceItem(_:)), keyEquivalent: "")
                own.target = self
                own.representedObject = SourceMenuChoice(index: n, source: .own)
                own.state = (current == .own) ? .on : .off
                own.isEnabled = state.attached
                sub.addItem(own)

                for opt in mirrorSources {
                    let item = NSMenuItem(title: "Mirror: \(opt.name)",
                                          action: #selector(setSourceItem(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = SourceMenuChoice(index: n, source: .mirror(opt.fingerprint))
                    item.state = (current == .mirror(opt.fingerprint)) ? .on : .off
                    item.isEnabled = state.attached
                    sub.addItem(item)
                }

                // POC 4J-3d (Feature B) — 90° portrait toggle. Own monitors only;
                // disabled (with a tooltip) for a mirror monitor, whose shape
                // follows the real display it mirrors.
                sub.addItem(.separator())
                let isOwn = (current == .own)
                let isPortrait = app?.monitorIsPortrait(index: n) ?? false
                let rotate = NSMenuItem(
                    title: isPortrait ? "Rotate to Landscape" : "Rotate 90° (Portrait)",
                    action: #selector(rotateMonitorItem(_:)), keyEquivalent: "")
                rotate.target = self
                rotate.representedObject = n
                rotate.isEnabled = state.attached && isOwn
                if !isOwn {
                    rotate.toolTip = "Unavailable while mirroring — the shape follows the real display."
                }
                sub.addItem(rotate)

                if n == state.monitorCount && state.monitorCount > 1 {
                    sub.addItem(.separator())
                    let remove = NSMenuItem(title: "Remove Monitor",
                                            action: #selector(removeMonitorItem), keyEquivalent: "")
                    remove.target = self
                    remove.isEnabled = state.attached
                    sub.addItem(remove)
                }
                parent.submenu = sub
                menu.addItem(parent)
            } else if n == state.monitorCount + 1 {
                // The next empty slot — clicking adds it.
                let item = NSMenuItem(title: "Monitor \(n)  —  Add",
                                      action: #selector(addMonitorItem), keyEquivalent: "")
                item.target = self
                item.indentationLevel = 1
                item.isEnabled = state.attached
                menu.addItem(item)
            } else {
                let item = NSMenuItem(title: "Monitor \(n)", action: nil, keyEquivalent: "")
                item.indentationLevel = 1
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        // Recenter — the universal action (⌘⌥R). Rigid group recenter.
        menu.addItem(action(#selector(recenter), "Recenter View", key: "r",
                            mods: [.command, .option], enabled: state.attached))

        // Move Mode (⌘⌥M) — Immersed unlock / VD grip-hold analogue.
        let move = action(#selector(toggleMoveMode), "Move Mode", key: "m",
                          mods: [.command, .option], enabled: state.attached)
        move.state = state.moveModeActive ? .on : .off
        menu.addItem(move)

        // Billboard (⌘⌥B) — VD "Head Lock" analogue. On = follows head fully.
        let billboard = action(#selector(toggleBillboard), "Billboard Mode (follow head)",
                               key: "b", mods: [.command, .option], enabled: state.attached)
        billboard.state = state.billboardFull ? .on : .off
        menu.addItem(billboard)

        // Identify Monitors (⌘⌥I) — macOS display-identify analogue.
        menu.addItem(action(#selector(identify), "Identify Monitors", key: "i",
                            mods: [.command, .option], enabled: state.attached))

        // Fix Display (POC 4J-3c) — re-assert the render view if a window gesture
        // (Mission Control / show-desktop) left the bare compositor showing.
        menu.addItem(action(#selector(fixDisplay), "Fix Display in Glasses", key: "",
                            mods: [], enabled: state.attached))

        menu.addItem(.separator())

        // POC 4J-3f — resolution-apply mode selector (menu-bar clicks fire
        // reliably; the AR-hosted Settings picker wasn't switching it). Radio group
        // reflecting the current mode.
        let modeItem = NSMenuItem(title: "Resolution Apply Mode", action: nil, keyEquivalent: "")
        let modeSub = NSMenu()
        let currentMode = app?.resolutionApplyMode ?? .liveSurgical
        for mode in AppDelegate.ResolutionApplyMode.allCases {
            let item = NSMenuItem(title: mode.label,
                                  action: #selector(setResolutionModeItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == currentMode) ? .on : .off
            modeSub.addItem(item)
        }
        modeItem.submenu = modeSub
        menu.addItem(modeItem)

        menu.addItem(.separator())

        // Layouts submenu (Immersed "Screen Configuration Slots").
        let layoutsItem = NSMenuItem(title: "Layouts", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let list = app?.layoutList ?? []
        if list.isEmpty {
            let none = NSMenuItem(title: "No saved layouts", action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        } else {
            for layout in list {
                let item = NSMenuItem(title: layout.name,
                                      action: #selector(applyLayoutItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = layout.id
                submenu.addItem(item)
            }
        }
        submenu.addItem(.separator())
        let save = NSMenuItem(title: "Save Current as Layout…",
                              action: #selector(saveLayout), keyEquivalent: "")
        save.target = self
        save.isEnabled = state.attached && (app?.canSaveLayout ?? false)
        submenu.addItem(save)
        layoutsItem.submenu = submenu
        menu.addItem(layoutsItem)

        menu.addItem(.separator())

        // Beta 5.0a — runtime log verbosity (Air feedback #10, the "Spring Boot"
        // ask). Mirrored in Settings ▸ About; the choice persists across launches.
        let logItem = NSMenuItem(title: "Log Level", action: nil, keyEquivalent: "")
        let logSub = NSMenu()
        let currentLevel = app?.logLevel ?? .info
        for level in LogLevel.allCases {
            let it = NSMenuItem(title: level.title,
                                action: #selector(setLogLevelItem(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = level.rawValue
            it.state = (level == currentLevel) ? .on : .off
            logSub.addItem(it)
        }
        logItem.submenu = logSub
        menu.addItem(logItem)

        menu.addItem(.separator())

        menu.addItem(action(#selector(openSettings), "Settings…", key: ",",
                            mods: [.command], enabled: true))
        menu.addItem(action(#selector(quit), "Quit", key: "q",
                            mods: [.command], enabled: true))
    }

    /// Build a standard action item targeting this controller.
    private func action(_ sel: Selector, _ title: String, key: String,
                        mods: NSEvent.ModifierFlags, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        item.isEnabled = enabled
        return item
    }

    // MARK: - Actions (thin dispatch into the command layer)

    @objc private func addMonitorItem() { commands.addMonitor() }
    @objc private func removeMonitorItem() { commands.removeMonitor() }

    @objc private func setSourceItem(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? SourceMenuChoice else { return }
        commands.setMonitorSource(index: choice.index, choice.source)
    }

    @objc private func rotateMonitorItem(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int else { return }
        let portrait = app?.monitorIsPortrait(index: index) ?? false
        commands.setMonitorOrientation(index: index, portrait: !portrait)
    }

    @objc private func setResolutionModeItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = AppDelegate.ResolutionApplyMode(rawValue: raw) else { return }
        app?.resolutionApplyMode = mode
    }

    @objc private func setLogLevelItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let level = LogLevel(rawValue: raw) else { return }
        app?.logLevel = level
    }

    @objc private func recenter() { commands.recenterWall() }
    @objc private func toggleMoveMode() { commands.toggleMoveMode() }
    @objc private func identify() { commands.identifyMonitors() }
    @objc private func fixDisplay() { commands.fixDisplay() }

    @objc private func applyLayoutItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        commands.applyLayout(id: id)
    }

    @objc private func saveLayout() {
        let alert = NSAlert()
        alert.messageText = "Save Layout"
        alert.informativeText = "Name this arrangement (AR placement + macOS monitor order)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = "Layout"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            commands.saveCurrentLayout(name: field.stringValue)
        }
    }
    @objc private func toggleBillboard() { commands.toggleBillboard() }
    @objc private func openSettings() { app?.openSettings() }
    @objc private func quit() { commands.quit() }
}
