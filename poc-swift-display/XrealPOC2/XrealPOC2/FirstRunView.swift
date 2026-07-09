//
//  FirstRunView.swift
//  XrealPOC2
//
//  POC 4J-3b (Task 3) — the first-run welcome flow (design reference §B4). A
//  small paged window: permissions checklist with live status, the one-time
//  "Use as: Extended Display" note (POC 4F), and "plug in your glasses" →
//  auto-create Monitor 1. Finishing shows a brief in-AR tutorial overlay that
//  fades. Skippable at every step. No account, no telemetry.

import SwiftUI
import Combine
import CoreGraphics
import ApplicationServices

@MainActor
final class FirstRunModel: ObservableObject {
    @Published var accessibilityGranted = false
    @Published var screenRecordingGranted = false
    @Published var glassesConnected = false

    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        refresh()
    }

    /// Re-read live permission + connection state (driven by a 1 s timer in the
    /// view, so the checklist reflects grants made in System Settings).
    func refresh() {
        accessibilityGranted = AXIsProcessTrusted()
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        glassesConnected = app?.isAttached ?? false
    }

    func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func requestScreenRecording() {
        // Triggers the system prompt the first time; afterwards deep-links to the
        // pane so the user can flip the toggle.
        _ = CGRequestScreenCaptureAccess()
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    func finish() { app?.completeFirstRun(showTutorial: true) }
    func skip() { app?.completeFirstRun(showTutorial: false) }

    private func open(_ urlString: String) {
        if let url = URL(string: urlString) { NSWorkspace.shared.open(url) }
    }
}

struct FirstRunView: View {
    @ObservedObject var model: FirstRunModel
    @State private var step = 0
    private let lastStep = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            content
            Spacer()
            Divider()
            HStack {
                Button("Skip Setup") { model.skip() }
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                if step < lastStep {
                    Button("Next") { step += 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Finish") { model.finish() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 480, height: 400)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            model.refresh()
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case 0: welcome
        case 1: permissions
        case 2: extendedDisplay
        default: connect
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Welcome to XrealPOC2").font(.largeTitle).bold()
            Text("A few quick steps to get your virtual monitors floating in front of you. This runs once — everything else lives in the menu-bar icon.")
                .foregroundStyle(.secondary)
            Label("Menu-bar agent — no Dock icon.", systemImage: "eyeglasses")
                .foregroundStyle(.secondary)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Permissions").font(.title2).bold()
            Text("These are needed for global hotkeys and screen capture. Grant them in System Settings — the checkmarks update automatically.")
                .font(.callout).foregroundStyle(.secondary)
            permissionRow(
                granted: model.accessibilityGranted,
                title: "Accessibility",
                subtitle: "Global hotkeys + cursor confinement",
                button: "Open Settings", action: model.openAccessibilitySettings)
            permissionRow(
                granted: model.screenRecordingGranted,
                title: "Screen Recording",
                subtitle: "Mirrors your desktops onto the virtual monitors",
                button: "Grant…", action: model.requestScreenRecording)
        }
    }

    private func permissionRow(granted: Bool, title: String, subtitle: String,
                               button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? .green : .secondary)
                .font(.title2)
            VStack(alignment: .leading) {
                Text(title).bold()
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button(button, action: action) }
        }
    }

    private var extendedDisplay: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("One-time display setup").font(.title2).bold()
            Text("The first time a virtual monitor appears, macOS may ask how to use it. Choose **“Use as: Extended Display”** (not Mirror) in System Settings → Displays. You only do this once per Mac.")
                .foregroundStyle(.secondary)
            Label("Extended Display — so each monitor is its own space.",
                  systemImage: "rectangle.on.rectangle")
                .foregroundStyle(.secondary)
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Plug in your glasses").font(.title2).bold()
            HStack(spacing: 12) {
                Image(systemName: model.glassesConnected ? "checkmark.circle.fill" : "cable.connector")
                    .foregroundStyle(model.glassesConnected ? .green : .secondary)
                    .font(.title2)
                Text(model.glassesConnected
                     ? "Connected — Monitor 1 is up. Put the glasses on and press Finish."
                     : "Connect the Xreal glasses over USB-C. Monitor 1 will be created automatically.")
                    .foregroundStyle(.secondary)
            }
            Text("After Finish, a short in-glasses tip shows the three essentials: ⌘⌥R recenter, ⌘⌥M move, and the menu-bar icon for the rest.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
