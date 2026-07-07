//
//  ScreenCapture.swift
//  XrealPOC2
//
//  POC 4B — Live ScreenCaptureKit capture of the main display, exposed
//  to the renderer as an MTLTexture that updates per frame. The renderer
//  binds the latest texture into the fragment shader's slot 0 each draw;
//  if capture hasn't produced a frame yet (or permission is denied), the
//  renderer falls back to the POC 4A static test image.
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

    /// Begin capturing the main display. Asynchronous: returns once the
    /// stream has started (or throws if it can't). First call on a fresh
    /// install triggers the macOS Screen Recording permission prompt.
    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )

        guard let mainDisplay = content.displays.first(where: {
            $0.displayID == CGMainDisplayID()
        }) ?? content.displays.first else {
            throw NSError(
                domain: "ScreenCapture",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "No displays available"]
            )
        }

        // Belt-and-suspenders: our window lives on the 3840x1080 glasses
        // display, the capture targets the main (laptop) display — so the
        // recursion case shouldn't physically happen. Excluding our app
        // anyway costs nothing and protects against single-display debug
        // sessions.
        let ourApps = content.applications.filter {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier
        }

        let filter = SCContentFilter(
            display: mainDisplay,
            excludingApplications: ourApps,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        config.width = mainDisplay.width
        config.height = mainDisplay.height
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
        print("SCStream started — capturing display \(mainDisplay.displayID) at \(mainDisplay.width)x\(mainDisplay.height)")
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

        // Heartbeat at roughly 1 Hz so the console shows liveness without
        // spamming. Assumes ~60 fps capture; the print is cheap.
        if count % 60 == 1 {
            pocPrint("[capture] frame=\(count) size=\(width)x\(height)")
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("SCStream stopped with error: \(error.localizedDescription)")
    }
}
