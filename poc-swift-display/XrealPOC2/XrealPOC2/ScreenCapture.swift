//
//  ScreenCapture.swift
//  XrealPOC2
//
//  POC 4B — Live ScreenCaptureKit capture exposed to the renderer as an
//  MTLTexture that updates per frame. The renderer binds the latest
//  texture into the fragment shader's slot 0 each draw; if capture hasn't
//  produced a frame yet (or permission is denied), the renderer falls
//  back to the POC 4A static test image.
//
//  POC 4I — the capture target is the "Xreal Monitor 1" content virtual
//  display (not the main display), at native pixels: the content display
//  is 5120×1440 HiDPI, so the stream is configured for the full
//  10240×2880 backing store (AV-4/H4 — text sharpness is the whole point
//  of the big virtual monitor).
//

import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import Metal

final class ScreenCapture: NSObject, SCStreamDelegate, SCStreamOutput {

    private let device: MTLDevice
    private var textureCache: CVMetalTextureCache!
    private var stream: SCStream?

    // The capture callback runs on a high-priority background queue; the
    // renderer reads `latestTexture` on the main thread inside draw(in:).
    // The lock guards the swap. We retain the CVMetalTexture alongside the
    // MTLTexture because the texture's IOSurface backing is tied to the
    // CVMetalTexture's lifetime — drop the wrapper and the GPU may read
    // freed memory.
    private let lock = NSLock()
    private var _cvTexture: CVMetalTexture?
    private var _mtlTexture: MTLTexture?
    private var _frameCount: Int = 0

    // POC 4I — expected frame size (content display's native pixels), used
    // to verify SCK routed the stream to the right display on the first
    // frame. FB17797423 (streams delivering another display's content with
    // multiple virtual displays live) did not reproduce on 26.5, but this
    // is the re-check in the real two-virtual config.
    private var expectedWidth = 0
    private var expectedHeight = 0

    // POC 4J-3f — the display id this stream was asked to capture, for a
    // diagnostic that ties each renderer quad's texture back to its source
    // display (a "panel N shows monitor M" report → is the wrong DISPLAY wired to
    // the quad, or is the right display showing the wrong content?).
    private(set) var targetDisplayID: CGDirectDisplayID = 0

    // POC 4J-3f (B) — fired ONCE on the main queue when the first COMPLETE frame
    // is decoded, so the "Adjusting resolution…" cover can lift exactly when the
    // rebuilt monitor's content is actually on screen (not on a fixed timer).
    // Guarded by `lock`: set on the main thread right after init (before the
    // stream starts, so a frame can't beat it), read+cleared on the capture queue
    // when the first frame lands.
    private var _onFirstFrame: (() -> Void)?
    var onFirstFrame: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onFirstFrame }
        set { lock.lock(); _onFirstFrame = newValue; lock.unlock() }
    }

    init(device: MTLDevice) throws {
        self.device = device
        super.init()

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            device,
            nil,
            &cache
        )
        guard status == kCVReturnSuccess, let cache = cache else {
            throw NSError(
                domain: "ScreenCapture",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "CVMetalTextureCacheCreate failed"]
            )
        }
        self.textureCache = cache
    }

    /// Latest captured frame as an MTLTexture, or nil if no frame has
    /// arrived yet. Renderer calls this each draw and falls back to the
    /// static test image when nil.
    func latestTexture() -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        return _mtlTexture
    }

    // POC 4J-2 — a short label ("Monitor 1"…) so multi-stream logs are
    // distinguishable, and the capture scale (1 = logical points, 2 = native
    // HiDPI backing). 4I proved 2× native; 4J-2 keeps it the default but 3
    // simultaneous streams cost more (see 4J2_NOTES) — drop to 1 if bandwidth
    // forces it.
    private var label = "?"

    /// Begin capturing a display: a content virtual display (`own` monitors) or,
    /// as of POC 4J-3c, a REAL display (a `mirror`-source monitor). Asynchronous:
    /// returns once the stream has started (or throws if it can't). First call on
    /// a fresh install triggers the macOS Screen Recording permission prompt.
    /// `captureScale` multiplies the logical size (2 = native pixels for own; 1
    /// for a mirror source, which is already high-res).
    func start(contentDisplayID: CGDirectDisplayID, captureScale: Int = 2, label: String = "?") async throws {
        self.label = label
        self.targetDisplayID = contentDisplayID
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )

        // POC 4I routing evidence: with the mirror live, the glasses must
        // be ABSENT from this list and both virtuals present (probe 5).
        let inventory = content.displays
            .map { "\($0.displayID)(\($0.width)x\($0.height))" }
            .joined(separator: " ")
        Log.info(.capture, "[\(label)] SCK displays: [\(inventory)] — targeting id=\(contentDisplayID)")

        guard let target = content.displays.first(where: {
            $0.displayID == contentDisplayID
        }) else {
            throw NSError(
                domain: "ScreenCapture",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey:
                    "Content display id=\(contentDisplayID) not in SCK enumeration"]
            )
        }

        // POC 4J-3b — do NOT exclude our own app. The render window lives on the
        // compositor virtual, and capture only ever targets a CONTENT virtual, so
        // the recursion case can't physically happen. Excluding our app used to be
        // "free", but it also hid our user-facing windows (Settings, first-run)
        // when the user drags them onto a content monitor — they'd never show in
        // AR. Capture everything on the target display so those windows appear.
        let filter = SCContentFilter(
            display: target,
            excludingApplications: [],
            exceptingWindows: []
        )

        // SCDisplay reports logical points; the content display is HiDPI
        // (scale 2), so request 2× to capture the native backing store
        // (probe 3: cfg at logical size delivers logical pixels — the AV-4
        // Retina question, resolved here in favor of native).
        let config = SCStreamConfiguration()
        config.width = target.width * captureScale
        config.height = target.height * captureScale
        expectedWidth = config.width
        expectedHeight = config.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.showsCursor = true
        config.capturesAudio = false

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(
            self,
            type: .screen,
            sampleHandlerQueue: DispatchQueue.global(qos: .userInteractive)
        )
        try await stream.startCapture()
        self.stream = stream
        Log.info(.capture, "[\(label)] SCStream started — display \(target.displayID) " +
            "(\(target.width)x\(target.height) points) at \(config.width)x\(config.height) px")
    }

    /// Stop the stream (mirror-architecture teardown — the source display
    /// is about to be released). Fire-and-forget: the stream object is
    /// dropped immediately; the completion only logs.
    func stop() {
        guard let stream = stream else { return }
        self.stream = nil
        stream.stopCapture { error in
            if let error {
                Log.warn(.capture, "SCStream stop error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, type == .screen else { return }

        // SCStream tags every sample with a status attachment. .complete
        // means there's a usable frame; .idle/.blank/.suspended carry no
        // new pixels and should be skipped.
        if let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let firstAttachment = attachmentsArray.first,
           let statusRaw = firstAttachment[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        var cvTextureOut: CVMetalTexture?
        let result = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm_srgb,    // matches MTKView.colorPixelFormat
            width, height, 0,
            &cvTextureOut
        )
        guard result == kCVReturnSuccess,
              let cvTexture = cvTextureOut,
              let mtlTexture = CVMetalTextureGetTexture(cvTexture)
        else {
            return
        }

        lock.lock()
        _cvTexture = cvTexture
        _mtlTexture = mtlTexture
        _frameCount += 1
        let count = _frameCount
        lock.unlock()

        // POC 4I — first-frame routing verification (FB17797423 re-check
        // with two virtual displays live): the buffer must be the content
        // display's native size, not another display's.
        if count == 1 {
            if width == expectedWidth && height == expectedHeight {
                Log.info(.capture, "[\(label)] routing OK — first frame \(width)x\(height) matches content display")
            } else {
                Log.info(.capture, "[\(label)] routing MISMATCH (FB17797423?) — first frame " +
                    "\(width)x\(height), expected \(expectedWidth)x\(expectedHeight)")
            }
            // POC 4J-3f (B) — signal the first frame once so the wait cover can lift.
            lock.lock(); let cb = _onFirstFrame; _onFirstFrame = nil; lock.unlock()
            if let cb { DispatchQueue.main.async(execute: cb) }
        }

        // Heartbeat at roughly 1 Hz so the console shows liveness without
        // spamming. Assumes ~60 fps capture; the print is cheap.
        if count % 60 == 1 {
            Log.debug(.capture, tag: "frame", "[\(label)] frame=\(count) size=\(width)x\(height)")
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("SCStream stopped with error: \(error.localizedDescription)")
    }
}
