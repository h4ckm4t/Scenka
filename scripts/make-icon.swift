// Draws Scenka's app icon: the letter S made of Matrix code rain, on a dark
// phosphor screen. Writes an .iconset and, with iconutil, Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift            # Resources/AppIcon.icns + docs/images/icon.png
//
// Every size is drawn on its own (not scaled down from 1024 px): big icons get
// a fine grid of glyphs, small ones fewer and larger cells, the smallest a solid S.
import AppKit
import CoreImage
import CoreText

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let katakana = Array("ｦｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾉﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾖﾗﾘﾙﾚﾛﾜﾝ").map(String.init)
let digits = Array("0123456789").map(String.init)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

/// Same numbers every run, so the icon does not change between builds.
struct Random {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() * Double(range.count)) % range.count }
}

/// Apple's icon shape: a superellipse, close to the continuous-corner squircle.
func squircle(_ rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let n = 5.0, steps = 720
    let a = rect.width / 2, b = rect.height / 2
    for i in 0...steps {
        let t = Double(i) / Double(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = rect.midX + a * CGFloat(copysign(pow(abs(c), 2 / n), c))
        let y = rect.midY + b * CGFloat(copysign(pow(abs(s), 2 / n), s))
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func context(_ size: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return ctx
}

/// The letter as a path, filling `size` and centred in `rect`.
func letterPath(_ letter: String, fontName: String, in rect: CGRect, size: CGSize) -> CGPath {
    let font = CTFontCreateWithName(fontName as CFString, size.height * 1.32, nil)
    var chars = Array(letter.utf16)
    var glyphs = [CGGlyph](repeating: 0, count: chars.count)
    CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count)
    let glyphPath = CTFontCreatePathForGlyph(font, glyphs[0], nil)!
    let box = glyphPath.boundingBoxOfPath
    var transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
        .scaledBy(x: size.width / box.width, y: size.height / box.height)
        .translatedBy(x: -box.midX, y: -box.midY)
    return glyphPath.copy(using: &transform)!
}

/// Fraction of a cell covered by the letter (sampled on a small grid).
func coverage(_ path: CGPath, cell: CGRect) -> Double {
    var inside = 0, total = 0
    for i in 0..<4 {
        for j in 0..<6 {
            let p = CGPoint(x: cell.minX + cell.width * (Double(i) + 0.5) / 4, y: cell.minY + cell.height * (Double(j) + 0.5) / 6)
            if path.contains(p, using: .winding) { inside += 1 }
            total += 1
        }
    }
    return Double(inside) / Double(total)
}

func drawGlyph(_ ctx: CGContext, _ text: String, mirrored: Bool, in cell: CGRect, color: CGColor, font: CTFont) {
    let attributed = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ])
    let line = CTLineCreateWithAttributedString(attributed)
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    ctx.saveGState()
    ctx.translateBy(x: cell.midX, y: cell.midY)
    if mirrored { ctx.scaleBy(x: -1, y: 1) }
    ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func blurred(_ image: CGImage, radius: Double) -> CGImage {
    let ci = CIImage(cgImage: image).clampedToExtent()
        .applyingGaussianBlur(sigma: radius)
        .cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return CIContext(options: [.workingColorSpace: space]).createCGImage(ci, from: ci.extent)!
}

func render(size: Int, columns: Int) -> CGImage {
    let s = CGFloat(size)
    let body = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = squircle(body)
    let letter = letterPath("S", fontName: "AvenirNext-Heavy", in: body.offsetBy(dx: 0, dy: body.height * 0.005),
                            size: CGSize(width: body.width * 0.6, height: body.height * 0.76))

    // Layers: the dim rain behind, the bright glyphs of the letter, both clipped to the shape.
    let rain = context(size), lit = context(size)
    var random = Random(state: 0x5CE7_4A11)

    if columns > 0 {
        let cellW = body.width / CGFloat(columns)
        let cellH = cellW / 0.62
        let rows = Int((body.height / cellH).rounded(.up)) + 1
        let font = CTFontCreateWithName("HiraginoSans-W6" as CFString, cellH * 0.74, nil)
        for column in 0..<columns {
            // Each column has a falling drop: a bright head and a fading trail above it.
            let head = random.int(2..<(rows + 4))
            let trail = random.int(5..<(rows - 1))
            for row in 0..<rows {
                let cell = CGRect(x: body.minX + CGFloat(column) * cellW, y: body.maxY - CGFloat(row + 1) * cellH,
                                  width: cellW, height: cellH)
                let useDigit = random.next() < 0.18
                let text = useDigit ? digits[random.int(0..<digits.count)] : katakana[random.int(0..<katakana.count)]
                let covered = coverage(letter, cell: cell)
                if covered > 0 {
                    // Clipped to the letter below, so its outline stays sharp.
                    let flicker = 0.75 + 0.25 * random.next()
                    let color = CGColor(srgbRed: 0.5 + 0.4 * flicker, green: 1, blue: 0.6 + 0.3 * flicker, alpha: 1)
                    drawGlyph(lit, text, mirrored: !useDigit, in: cell, color: color, font: font)
                    if covered > 0.5 { continue }
                }
                let distance = head - row
                var level = 0.06 + 0.05 * random.next()
                if distance == 0 {
                    level = 0.6
                } else if distance > 0 && distance <= trail {
                    level = max(level, 0.42 * pow(1 - Double(distance) / Double(trail), 1.5))
                }
                let color = distance == 0
                    ? CGColor(srgbRed: 0.75, green: 1, blue: 0.8, alpha: level)
                    : CGColor(srgbRed: 0.05, green: 0.85, blue: 0.3, alpha: level)
                drawGlyph(rain, text, mirrored: !useDigit, in: cell, color: color, font: font)
            }
        }
    } else {
        // Tiny sizes: a solid letter reads better than glyphs a pixel wide.
        lit.addPath(letter)
        lit.setFillColor(CGColor(srgbRed: 0.62, green: 1, blue: 0.72, alpha: 1))
        lit.fillPath()
        for i in 0..<7 {
            let x = body.minX + body.width * (0.08 + 0.14 * CGFloat(i))
            let length = body.height * CGFloat(0.25 + 0.45 * random.next())
            let top = body.maxY - body.height * CGFloat(0.05 + 0.3 * random.next())
            rain.setFillColor(CGColor(srgbRed: 0.05, green: 0.8, blue: 0.3, alpha: 0.35))
            rain.fill(CGRect(x: x, y: top - length, width: max(1, s / 64), height: length))
        }
    }

    let out = context(size)
    // Shadow under the shape, as macOS icons have.
    out.saveGState()
    out.setShadow(offset: CGSize(width: 0, height: -s * 10 / 1024), blur: s * 22 / 1024,
                  color: CGColor(gray: 0, alpha: 0.45))
    out.addPath(shape)
    out.setFillColor(CGColor(srgbRed: 0.01, green: 0.04, blue: 0.02, alpha: 1))
    out.fillPath()
    out.restoreGState()

    out.saveGState()
    out.addPath(shape)
    out.clip()
    // Phosphor screen: dark green, a little lighter in the middle.
    let screen = CGGradient(colorsSpace: space, colors: [
        CGColor(srgbRed: 0.03, green: 0.13, blue: 0.06, alpha: 1),
        CGColor(srgbRed: 0.005, green: 0.03, blue: 0.012, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    out.drawRadialGradient(screen, startCenter: CGPoint(x: body.midX, y: body.midY + body.height * 0.08), startRadius: 0,
                           endCenter: CGPoint(x: body.midX, y: body.midY), endRadius: body.width * 0.75, options: [.drawsAfterEndLocation])
    out.draw(rain.makeImage()!, in: CGRect(x: 0, y: 0, width: s, height: s))

    // The letter: a dark halo that lifts it off the rain, a green body, then
    // glyphs clipped to its outline, with a wide and a tight glow.
    let shapeLayer = context(size)
    shapeLayer.addPath(letter)
    shapeLayer.setFillColor(CGColor(srgbRed: 0.1, green: 0.75, blue: 0.32, alpha: columns > 0 ? 0.28 : 0))
    shapeLayer.fillPath()
    shapeLayer.saveGState()
    shapeLayer.addPath(letter)
    shapeLayer.clip()
    shapeLayer.draw(lit.makeImage()!, in: CGRect(x: 0, y: 0, width: s, height: s))
    shapeLayer.restoreGState()
    let litImage = shapeLayer.makeImage()!
    out.saveGState()
    out.setShadow(offset: .zero, blur: s * 34 / 1024, color: CGColor(gray: 0, alpha: 1))
    out.addPath(letter)
    out.setFillColor(CGColor(gray: 0, alpha: 0.9))
    out.fillPath()
    out.restoreGState()
    out.setBlendMode(.plusLighter)
    out.setAlpha(0.55)
    out.draw(blurred(litImage, radius: Double(s) * 26 / 1024), in: CGRect(x: 0, y: 0, width: s, height: s))
    out.setAlpha(0.8)
    out.draw(blurred(litImage, radius: Double(s) * 7 / 1024), in: CGRect(x: 0, y: 0, width: s, height: s))
    out.setAlpha(1)
    out.setBlendMode(.normal)
    out.draw(litImage, in: CGRect(x: 0, y: 0, width: s, height: s))

    // Old CRT: faint scan lines and darker corners.
    if size >= 128 {
        let step = max(2, s / 256)
        out.setFillColor(CGColor(gray: 0, alpha: 0.16))
        var y = body.minY
        while y < body.maxY {
            out.fill(CGRect(x: body.minX, y: y, width: body.width, height: step / 2))
            y += step
        }
    }
    let vignette = CGGradient(colorsSpace: space, colors: [
        CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.55),
    ] as CFArray, locations: [0.55, 1])!
    out.drawRadialGradient(vignette, startCenter: CGPoint(x: body.midX, y: body.midY), startRadius: 0,
                           endCenter: CGPoint(x: body.midX, y: body.midY), endRadius: body.width * 0.74, options: [])
    // Glass edge: a thin light rim at the top.
    out.restoreGState()
    out.saveGState()
    out.addPath(shape)
    out.setLineWidth(max(1, s * 3 / 1024))
    out.setStrokeColor(CGColor(srgbRed: 0.5, green: 1, blue: 0.65, alpha: 0.18))
    out.strokePath()
    out.restoreGState()
    return out.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

// Pixel size → glyph columns across the icon (0 = solid letter).
let columnsFor: [Int: Int] = [16: 0, 32: 0, 64: 0, 128: 12, 256: 16, 512: 22, 1024: 28]
var images: [Int: CGImage] = [:]
for (size, columns) in columnsFor { images[size] = render(size: size, columns: columns) }
for base in [16, 32, 128, 256, 512] {
    writePNG(images[base]!, to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(images[base * 2]!, to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let icns = root.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try! task.run()
task.waitUntilExit()
let preview = root.appendingPathComponent("docs/images/icon.png")
try? FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
writePNG(images[512]!, to: preview)
print(task.terminationStatus == 0 ? "Zapisano \(icns.path) i \(preview.path)" : "iconutil: błąd \(task.terminationStatus)")
