//
//  RebuildCoverWindow.swift
//  XrealPOC2
//
//  Black "keep your head still" cover for the gap in a full resolution rebuild
//  (user request 2026-11-02). The renderer's head-locked "Adjusting
//  resolution…" cover only lives as long as the render window; once the
//  rebuild tears the mirror path down, the glasses show their raw SBS extended
//  desktop (and, with the early mirror, briefly the new compositor's bare
//  desktop) for ~2 s. This plain AppKit window sits on whatever the glasses
//  currently show until the new render window is up.
//

import Cocoa

final class RebuildCoverWindow {
    private let window: NSWindow

    init(message: String) {
        window = NSWindow(contentRect: .zero, styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle,
                                     .fullScreenAuxiliary]
        window.contentView = StereoCaptionView(message: message)
    }

    /// Place (or re-place) the cover over `frame` (AppKit coordinates) and
    /// bring it to the front without taking key focus.
    func show(frame: CGRect) {
        if window.frame != frame { window.setFrame(frame, display: true) }
        window.orderFrontRegardless()
    }

    func close() {
        window.orderOut(nil)
    }
}

/// Black view with the caption drawn twice — centred in the left and right
/// halves — so it reads as one message on a side-by-side (SBS) display, where
/// each half goes to one eye.
private final class StereoCaptionView: NSView {
    private let message: String

    init(message: String) {
        self.message = message
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(14, bounds.height * 0.045), weight: .medium),
            .foregroundColor: NSColor(white: 0.85, alpha: 1),
            .paragraphStyle: style,
        ]
        let text = message as NSString
        let half = bounds.width / 2
        for eye in 0..<2 {
            let eyeRect = NSRect(x: CGFloat(eye) * half, y: 0, width: half, height: bounds.height)
            let width = eyeRect.width * 0.8
            let height = text.boundingRect(with: NSSize(width: width, height: eyeRect.height),
                                           options: [.usesLineFragmentOrigin],
                                           attributes: attrs).height
            let r = NSRect(x: eyeRect.midX - width / 2, y: eyeRect.midY - height / 2,
                           width: width, height: height)
            text.draw(with: r, options: [.usesLineFragmentOrigin], attributes: attrs)
        }
    }
}
