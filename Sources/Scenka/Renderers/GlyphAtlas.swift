import AppKit
import CoreText
import Metal

/// Glyph texture for code-rain scenes. Each glyph sits in its own cell of a
/// grid; the mipmaps give clean edges when glyphs are drawn small.
struct GlyphAtlas {
    let texture: MTLTexture
    let columns: Int
    let rows: Int
    let count: Int
    /// Cell height in pixels.
    let cellPx: Int
    /// Cell width relative to its height.
    let aspect: CGFloat

    struct Glyph {
        let text: String
        let mirrored: Bool
    }

    static func make(device: MTLDevice, queue: MTLCommandQueue, glyphs: [Glyph],
                     fontName: String?, aspect: CGFloat, cellPx: Int = 128) -> GlyphAtlas? {
        let glyphs = glyphs.isEmpty ? [Glyph(text: "0", mirrored: false)] : glyphs
        let count = glyphs.count
        let columns = min(16, count)
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        let cellW = Int((CGFloat(cellPx) * aspect).rounded())
        let cellH = cellPx
        let width = columns * cellW
        let height = rows * cellH

        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let font = CTFontCreateWithName((fontName ?? "HiraginoSans-W5") as CFString, CGFloat(cellH) * 0.78, nil)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)

        for (index, glyph) in glyphs.enumerated() {
            let col = index % columns
            let row = index / columns
            // CGContext has its origin at the bottom; the first texture row is the top.
            let cell = CGRect(x: col * cellW, y: (rows - 1 - row) * cellH, width: cellW, height: cellH)
            let attributed = NSAttributedString(string: glyph.text, attributes: [
                fontKey: font,
                colorKey: CGColor(gray: 1, alpha: 1),
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard bounds.width > 0, bounds.height > 0 else { continue }

            var scale: CGFloat = 1
            let maxW = CGFloat(cellW) * 0.86
            let maxH = CGFloat(cellH) * 0.84
            if bounds.width > maxW { scale = min(scale, maxW / bounds.width) }
            if bounds.height > maxH { scale = min(scale, maxH / bounds.height) }

            ctx.saveGState()
            ctx.clip(to: cell)
            ctx.translateBy(x: cell.midX, y: cell.midY)
            if glyph.mirrored { ctx.scaleBy(x: -1, y: 1) }
            ctx.scaleBy(x: scale, y: scale)
            ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        guard let data = ctx.data else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: true)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width)

        if let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
        }
        return GlyphAtlas(texture: texture, columns: columns, rows: rows, count: count, cellPx: cellH, aspect: aspect)
    }
}

/// Glyph sets to choose from in the scene parameters.
enum GlyphSets {
    static let halfWidthKatakana = "ｦｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾉﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾖﾗﾘﾙﾚﾛﾜﾝ"

    static func glyphs(set: String, custom: String) -> [GlyphAtlas.Glyph] {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return unique(trimmed).map { GlyphAtlas.Glyph(text: $0, mirrored: false) }
        }
        switch set {
        case "binary":
            return plain("01")
        case "hex":
            return plain("0123456789ABCDEF")
        case "latin":
            return plain("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        case "runes":
            return plain("ᚠᚢᚦᚨᚱᚲᚷᚹᚺᚾᛁᛃᛇᛈᛉᛊᛏᛒᛖᛗᛚᛜᛞᛟ")
        default:
            // As in the film: mirrored half-width katakana, digits and a few symbols.
            return halfWidthKatakana.map { GlyphAtlas.Glyph(text: String($0), mirrored: true) }
                + plain("0123456789")
                + plain("Z:.\"=*+-<>¦|")
        }
    }

    private static func plain(_ text: String) -> [GlyphAtlas.Glyph] {
        text.map { GlyphAtlas.Glyph(text: String($0), mirrored: false) }
    }

    private static func unique(_ text: String) -> [String] {
        var seen = Set<Character>()
        return text.compactMap { ch in
            guard !ch.isWhitespace, !seen.contains(ch) else { return nil }
            seen.insert(ch)
            return String(ch)
        }
    }
}
