//
//  TextTextureFactory.swift
//  XrealPOC2
//
//  POC 4J-3b — renders short strings to Metal textures for the in-AR overlays:
//  the "Identify Monitors" numerals (Task 0.3) and the first-run tutorial caption
//  (Task 3). White glyphs on a transparent canvas, so the renderer's fragment
//  `tint` can recolor (selected = green) and fade (alpha) them with the same
//  pipeline the monitor quads use.
//
//  The glyph is drawn into a CoreGraphics bitmap (origin bottom-left, y-up), whose
//  first byte row is the BOTTOM of the image. Renderer's quad UVs assume a
//  top-left image origin (local +y → v=0), so we flip the rows on upload — the
//  cleanest way to keep text upright without touching the shared vertex buffer.
//
//  Not main-actor-isolated on purpose: it's driven only from Renderer.draw(in:)
//  and the command layer, both on the main thread. Textures are cached by string.

import Metal
import AppKit

final class TextTextureFactory {

    private let device: MTLDevice
    private var cache: [String: MTLTexture] = [:]

    init(device: MTLDevice) {
        self.device = device
    }

    /// A cached white-on-transparent texture of `text` (single line). The
    /// caller sizes the quad from `texture.width / texture.height` so glyphs
    /// aren't distorted.
    func texture(for text: String, fontSize: CGFloat = 320) -> MTLTexture? {
        let key = "\(fontSize)|\(text)"
        if let cached = cache[key] { return cached }
        guard let tex = makeTexture(text, fontSize: fontSize) else { return nil }
        cache[key] = tex
        return tex
    }

    private func makeTexture(_ text: String, fontSize: CGFloat) -> MTLTexture? {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let attr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attr.size()
        let pad: CGFloat = fontSize * 0.15
        let w = max(1, Int((textSize.width + pad * 2).rounded()))
        let h = max(1, Int((textSize.height + pad * 2).rounded()))
        let bytesPerRow = 4 * w

        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))

        // Draw in the default y-up space, then upload the bytes straight through
        // (NO row-flip): with this project's quad UVs (local +y → v=0) that lands
        // the glyph upright in AR. (An earlier row-flip rendered it upside down.)
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        attr.draw(at: CGPoint(x: pad, y: pad))
        NSGraphicsContext.restoreGraphicsState()

        guard let src = ctx.data else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                    withBytes: src, bytesPerRow: bytesPerRow)
        return tex
    }
}
