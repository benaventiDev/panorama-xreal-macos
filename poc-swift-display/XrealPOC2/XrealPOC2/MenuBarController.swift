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

        for n in 1...state.maxMonitors {
            let item = NSMenuItem(title: "", action: #selector(toggleMonitorSlot(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = n
            item.indentationLevel = 1
            if n <= state.monitorCount {
                item.state = .on
                if n == state.monitorCount {
                    // The last enabled monitor — clicking removes it (never below 1).
                    item.title = "Monitor \(n)  ·  2560×1440"
                    item.isEnabled = state.attached && state.monitorCount > 1
                } else {
                    item.title = "Monitor \(n)  ·  2560×1440"
                    item.isEnabled = false   // can't leave a gap by removing a middle one
                }
            } else if n == state.monitorCount + 1 {
                item.state = .off
                item.title = "Monitor \(n)  —  Add"
                item.isEnabled = state.attached
            } else {
                item.state = .off
                item.title = "Monitor \(n)"
                item.isEnabled = false
            }
            menu.addItem(item)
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

    @objc private func toggleMonitorSlot(_ sender: NSMenuItem) {
        let n = sender.tag
        let count = app?.menuState.monitorCount ?? 0
        if n == count + 1 {
            commands.addMonitor()
        } else if n == count {
            commands.removeMonitor()
        }
    }

    @objc private func recenter() { commands.recenterWall() }
    @objc private func toggleMoveMode() { commands.toggleMoveMode() }
    @objc private func identify() { commands.identifyMonitors() }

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
