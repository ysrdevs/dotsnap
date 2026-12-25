import AppKit
import CoreImage

/// The versions of a picture that hidden parts are cut from, each made once and kept while the picture is open.
final class Veil {
    let picture: CGImage
    /// The part of the picture that is kept, bare and as small as the list shows it, made in the background when
    /// a capture opens (`CanvasView`). In memory only: what is under a hidden part can be seen in it.
    var small: (frame: CGRect, image: CGImage)?
    private var pixelated: [Int: CGImage] = [:]
    private var blurred: [Int: CGImage] = [:]
    private static let filters = CIContext(options: [.cacheIntermediates: false])

    init(_ picture: CGImage) {
        self.picture = picture
    }

    /// The picture as blocks of `block` pixels: a small picture with one pixel for each block, to be drawn
    /// back large without smoothing. Every block is the average of what it covers.
    func blocks(_ block: Int) -> CGImage {
        let block = max(block, 2)
        if let made = pixelated[block] { return made }
        let width = max(Int((Double(picture.width) / Double(block)).rounded(.up)), 1)
        let height = max(Int((Double(picture.height) / Double(block)).rounded(.up)), 1)
        let small = Dots.bitmap(size: CGSize(width: width, height: height), scale: 1) { context in
            context.interpolationQuality = .high
            Render.put(picture, in: CGRect(x: 0, y: 0, width: width, height: height), context)
        } ?? picture
        pixelated[block] = small
        return small
    }

    /// The picture blurred by `radius` pixels. Made at a lower resolution, which a blur does not show.
    func blur(_ radius: Int) -> CGImage {
        let radius = max(radius, 2)
        if let made = blurred[radius] { return made }
        // A quarter of the radius is as coarse as the result can be without showing it.
        let shrink = max(CGFloat(radius) / 4, 1)
        let width = max(Int(CGFloat(picture.width) / shrink), 1)
        let height = max(Int(CGFloat(picture.height) / shrink), 1)
        let small = Dots.bitmap(size: CGSize(width: width, height: height), scale: 1) { context in
            context.interpolationQuality = .high
            Render.put(picture, in: CGRect(x: 0, y: 0, width: width, height: height), context)
        } ?? picture
        let source = CIImage(cgImage: small)
        let soft = source.clampedToExtent().applyingGaussianBlur(sigma: Double(CGFloat(radius) / shrink)).cropped(to: source.extent)
        let result = Self.filters.createCGImage(soft, from: source.extent) ?? small
        blurred[radius] = result
        return result
    }
}

/// Draws a capture with everything marked on it. The one place marks are drawn: the editor, the clipboard, a
/// saved file, a pinned picture and the small pictures of the list all come from here, so they cannot differ.
enum Render {
    /// Line widths, text sizes, step sizes and how coarsely a part is hidden, in points, for weights 1 to 3.
    static let widths: [CGFloat] = [3, 5, 8]
    static let textSizes: [CGFloat] = [15, 22, 32]
    static let stepRadii: [CGFloat] = [11, 14, 18]
    static let hideSizes: [CGFloat] = [8, 12, 18]

    static func pick(_ table: [CGFloat], _ weight: Int) -> CGFloat {
        table[min(max(weight, 1), table.count) - 1]
    }

    /// A picture drawn the right way up in a context that counts from the top.
    static func put(_ image: CGImage, in rect: CGRect, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    /// Draws the picture and its marks. The context counts in the picture's pixels from its top left; `picture`
    /// may be a smaller copy of the capture, it is laid over the same rectangle.
    static func draw(_ shot: Shot, picture: CGImage, veil: Veil, quality: CGInterpolationQuality = .high, in context: CGContext) {
        context.saveGState()
        // `.none` is for a picture looked at closely: each of its pixels a plain square.
        context.interpolationQuality = quality
        put(picture, in: shot.full, context)
        context.restoreGState()
        marks(shot, veil: veil, in: context)
    }

    /// Draws the marks alone, over whatever is in the context already.
    static func marks(_ shot: Shot, veil: Veil, in context: CGContext) {
        // Hidden parts lie lowest and marker pen over them, so neither ever covers something drawn.
        for mark in shot.marks where mark.kind == .hide { draw(mark, shot: shot, veil: veil, in: context) }
        for mark in shot.marks where mark.kind == .highlight { draw(mark, shot: shot, veil: veil, in: context) }
        for mark in shot.marks where mark.kind != .hide && mark.kind != .highlight { draw(mark, shot: shot, veil: veil, in: context) }
    }

    /// The capture as it is copied and saved: its kept part, at full size, with its marks.
    static func image(_ shot: Shot, picture: CGImage, veil: Veil? = nil) -> CGImage? {
        let frame = shot.frame.integral
        guard frame.width >= 1, frame.height >= 1 else { return nil }
        return Dots.bitmap(size: frame.size, scale: 1) { context in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            draw(shot, picture: picture, veil: veil ?? Veil(picture), in: context)
        }
    }

    /// A small copy for a list, no wider or taller than `side` pixels.
    static func thumb(_ shot: Shot, picture: CGImage, veil: Veil? = nil, side: CGFloat = 320) -> CGImage? {
        let frame = shot.frame.integral
        guard frame.width >= 1, frame.height >= 1 else { return nil }
        let factor = min(side / max(frame.width, frame.height), 1)
        let size = CGSize(width: max((frame.width * factor).rounded(), 1), height: max((frame.height * factor).rounded(), 1))
        // Shrinking a whole screen takes several frames. Where that was done beforehand, for this very part and
        // size, a plain copy of it gives the same pixels.
        var ready: CGImage?
        if let veil, veil.picture === picture, let small = veil.small, small.frame == frame,
           small.image.width == Int(size.width), small.image.height == Int(size.height) { ready = small.image }
        return Dots.bitmap(size: size, scale: 1) { context in
            if let ready {
                context.saveGState()
                context.interpolationQuality = .none
                put(ready, in: CGRect(origin: .zero, size: size), context)
                context.restoreGState()
            }
            context.scaleBy(x: size.width / frame.width, y: size.height / frame.height)
            context.translateBy(x: -frame.minX, y: -frame.minY)
            let veil = veil ?? Veil(picture)
            if ready == nil { draw(shot, picture: picture, veil: veil, in: context) } else { marks(shot, veil: veil, in: context) }
        }
    }

    // MARK: One mark

    static func draw(_ mark: Mark, shot: Shot, veil: Veil, in context: CGContext) {
        let scale = CGFloat(shot.scale)
        // Shadows are counted in the bitmap's own pixels, whatever the context is scaled by.
        let device = abs(context.ctm.a)
        func shadow(_ strength: CGFloat = 0.38) {
            context.setShadow(offset: CGSize(width: 0, height: -1.2 * scale * device), blur: 3.5 * scale * device, color: RGB.black.cg(Double(strength)))
        }
        context.saveGState()
        defer { context.restoreGState() }
        switch mark.kind {
        case .hide:
            let rect = mark.rect
            guard rect.width >= 1, rect.height >= 1 else { return }
            context.clip(to: rect)
            let size = max(Int((pick(hideSizes, mark.weight) * scale).rounded()), 2)
            if mark.style == .pixelate {
                context.interpolationQuality = .none
                put(veil.blocks(size), in: shot.full, context)
            } else {
                context.interpolationQuality = .high
                put(veil.blur(size), in: shot.full, context)
            }
        case .highlight:
            let rect = mark.rect
            guard rect.width >= 1, rect.height >= 1 else { return }
            let shape = CGPath(roundedRect: rect, cornerWidth: min(2 * scale, rect.width / 2), cornerHeight: min(2 * scale, rect.height / 2), transform: nil)
            // A marker pen darkens what is under it, which shows on a light page and not on a dark one: a
            // thin wash of the colour over it shows on both.
            context.setBlendMode(.multiply)
            context.setFillColor(mark.ink.marker.cg())
            context.addPath(shape)
            context.fillPath()
            context.setBlendMode(.normal)
            context.setFillColor(mark.ink.rgb.cg(0.22))
            context.addPath(shape)
            context.fillPath()
        case .line:
            shadow()
            context.setStrokeColor(mark.ink.rgb.cg())
            context.setLineWidth(pick(widths, mark.weight) * scale)
            context.setLineCap(.round)
            context.move(to: mark.a)
            context.addLine(to: mark.b)
            context.strokePath()
        case .arrow:
            shadow()
            context.setFillColor(mark.ink.rgb.cg())
            context.setStrokeColor(mark.ink.rgb.cg())
            let width = pick(widths, mark.weight) * scale
            context.setLineWidth(width * 0.3)
            context.setLineJoin(.round)
            // Filled and outlined as one shape, so the outline's shadow does not fall on the filling. The shape
            // is worked out in its own rectangle: without one it takes a bitmap as big as the whole picture.
            // The outline ends on the very edge of `bounds`, so there is a point to spare; the shadow is laid
            // down with the finished shape and may fall outside.
            context.beginTransparencyLayer(in: bounds(mark, scale: scale).insetBy(dx: -scale, dy: -scale), auxiliaryInfo: nil)
            context.addPath(arrow(from: mark.a, to: mark.b, width: width))
            context.drawPath(using: .fillStroke)
            context.endTransparencyLayer()
        case .box:
            shadow()
            let width = pick(widths, mark.weight) * scale
            let rect = mark.rect
            let radius = min(width * 1.4, rect.width / 2, rect.height / 2)
            context.setStrokeColor(mark.ink.rgb.cg())
            context.setLineWidth(width)
            context.setLineJoin(.round)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()
        case .step:
            let radius = pick(stepRadii, mark.weight) * scale
            let disc = CGRect(x: mark.a.x - radius, y: mark.a.y - radius, width: radius * 2, height: radius * 2)
            context.saveGState()
            shadow(0.45)
            context.setFillColor(mark.ink.rgb.cg())
            context.fillEllipse(in: disc)
            context.restoreGState()
            context.setStrokeColor(mark.ink.counter.cg(0.9))
            context.setLineWidth(max(radius * 0.11, 1))
            context.strokeEllipse(in: disc.insetBy(dx: radius * 0.16, dy: radius * 0.16))
            let font = NSFont.monospacedDigitSystemFont(ofSize: radius * (mark.number > 9 ? 0.92 : 1.12), weight: .bold)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(mark.number)", attributes: [.font: font, .foregroundColor: mark.ink.counter.ns()]))
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: mark.a.x - bounds.midX, y: mark.a.y + bounds.midY)
            CTLineDraw(line, context)
        case .text:
            shadow(0.5)
            let font = textFont(mark, scale: scale)
            let height = lineHeight(font)
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            for (index, text) in mark.text.components(separatedBy: "\n").enumerated() {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: mark.ink.rgb.ns()]))
                context.textPosition = CGPoint(x: mark.a.x, y: mark.a.y + CGFloat(index) * height + font.ascender)
                CTLineDraw(line, context)
            }
        }
    }

    static func textFont(_ mark: Mark, scale: CGFloat) -> NSFont {
        .systemFont(ofSize: pick(textSizes, mark.weight) * scale, weight: .bold)
    }

    static func lineHeight(_ font: NSFont) -> CGFloat {
        (font.ascender - font.descender + font.leading).rounded(.up)
    }

    /// An arrow as one shape: a shaft that widens from a rounded tail to the neck, and a head.
    static func arrow(from a: CGPoint, to b: CGPoint, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let dx = b.x - a.x, dy = b.y - a.y
        let length = max(sqrt(dx * dx + dy * dy), 0.001)
        let ux = dx / length, uy = dy / length
        let nx = -uy, ny = ux
        // A short arrow keeps its shape by getting smaller all over.
        let k = min(length / (width * 6.2), 1)
        let head = width * 4.4 * k, wing = width * 2.15 * k
        let neck = width * 0.5 * k, tail = width * 0.22 * k
        func at(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: a.x + ux * along + nx * across, y: a.y + uy * along + ny * across)
        }
        path.move(to: at(0, tail))
        path.addLine(to: at(length - head * 0.9, neck))
        path.addLine(to: at(length - head, wing))
        path.addLine(to: b)
        path.addLine(to: at(length - head, -wing))
        path.addLine(to: at(length - head * 0.9, -neck))
        path.addLine(to: at(0, -tail))
        path.closeSubpath()
        return path
    }

    // MARK: Where a mark is

    /// The rectangle a mark's drawing stays inside, shadow not counted.
    static func bounds(_ mark: Mark, scale: CGFloat) -> CGRect {
        switch mark.kind {
        case .arrow:
            let reach = pick(widths, mark.weight) * scale * 2.3
            return mark.rect.insetBy(dx: -reach, dy: -reach)
        case .line, .box:
            let half = pick(widths, mark.weight) * scale / 2
            return mark.rect.insetBy(dx: -half, dy: -half)
        case .highlight, .hide:
            return mark.rect
        case .step:
            let radius = pick(stepRadii, mark.weight) * scale
            return CGRect(x: mark.a.x - radius, y: mark.a.y - radius, width: radius * 2, height: radius * 2)
        case .text:
            let font = textFont(mark, scale: scale)
            let lines = mark.text.components(separatedBy: "\n")
            let width = lines.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
            return CGRect(x: mark.a.x, y: mark.a.y, width: max(width, font.pointSize * 0.5), height: CGFloat(lines.count) * lineHeight(font))
        }
    }

    /// Whether a point is on a mark, give or take `slack` pixels.
    static func hit(_ mark: Mark, at point: CGPoint, scale: CGFloat, slack: CGFloat) -> Bool {
        switch mark.kind {
        case .arrow, .line:
            return distance(point, mark.a, mark.b) <= max(pick(widths, mark.weight) * scale * (mark.kind == .arrow ? 1.1 : 0.5), slack)
        case .box:
            let reach = max(pick(widths, mark.weight) * scale / 2, slack)
            let outer = mark.rect.insetBy(dx: -reach, dy: -reach)
            let inner = mark.rect.insetBy(dx: reach, dy: reach)
            return outer.contains(point) && (inner.isNull || inner.width <= 0 || inner.height <= 0 || !inner.contains(point))
        case .highlight, .hide, .text:
            return bounds(mark, scale: scale).insetBy(dx: -slack / 2, dy: -slack / 2).contains(point)
        case .step:
            let radius = pick(stepRadii, mark.weight) * scale + slack / 2
            return hypot(point.x - mark.a.x, point.y - mark.a.y) <= radius
        }
    }

    /// How far a point is from the stretch between two others.
    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let squared = dx * dx + dy * dy
        guard squared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / squared, 0), 1)
        return hypot(p.x - (a.x + dx * t), p.y - (a.y + dy * t))
    }

    /// The points a chosen mark is reshaped by. A line has its two ends; a rectangle its four corners, each
    /// named by which of the mark's two points gives its x and which its y.
    static func handles(_ mark: Mark) -> [(point: CGPoint, x: Int, y: Int)] {
        switch mark.kind {
        case .arrow, .line: return [(mark.a, 0, 0), (mark.b, 1, 1)]
        case .box, .highlight, .hide:
            return [(mark.a, 0, 0), (CGPoint(x: mark.b.x, y: mark.a.y), 1, 0), (CGPoint(x: mark.a.x, y: mark.b.y), 0, 1), (mark.b, 1, 1)]
        case .text, .step: return []
        }
    }
}

/// Reading and writing picture files.
enum PictureFile {
    /// The bytes of a picture as PNG or JPEG. `scale` is written into the file, so a capture from a Retina
    /// screen opens at the size it had on screen.
    static func data(_ image: CGImage, format: FileFormat, scale: Double, quality: Double = 0.9) -> Data? {
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format == .png {
            // On several cores where that is possible, and otherwise by ImageIO: the picture read back is the same.
            return Packer.png(image) { written($0, "public.png", properties) } ?? written(image, "public.png", properties)
        }
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        // JPEG has no see-through parts: what was clear becomes white.
        return written(flattened(image) ?? image, "public.jpeg", properties)
    }

    /// A picture packed by ImageIO.
    static func written(_ image: CGImage, _ type: String, _ properties: [CFString: Any]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func flattened(_ image: CGImage, on colour: RGB = .white) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(colour.cg())
        context.fill(CGRect(origin: .zero, size: size))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The dots per inch a picture file says it has.
    static func dpi(_ url: URL) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        return properties[kCGImagePropertyDPIWidth] as? Double
    }
}

/// One pixel of a picture, for the checks.
struct Pixel: Equatable {
    var r: Int, g: Int, b: Int, a: Int

    func near(_ colour: RGB, by slack: Int = 6) -> Bool {
        abs(r - Int((colour.r * 255).rounded())) <= slack && abs(g - Int((colour.g * 255).rounded())) <= slack && abs(b - Int((colour.b * 255).rounded())) <= slack
    }
}

extension CGImage {
    /// The picture's pixels as plain sRGB bytes, four to a pixel, from the top row down.
    func bytes() -> [UInt8]? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let ok = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? data : nil
    }

    /// The colour at a pixel counted from the top left.
    func pixel(_ x: Int, _ y: Int) -> Pixel? {
        guard x >= 0, y >= 0, x < width, y < height, let one = cropping(to: CGRect(x: x, y: y, width: 1, height: 1)), let data = one.bytes() else { return nil }
        return Pixel(r: Int(data[0]), g: Int(data[1]), b: Int(data[2]), a: Int(data[3]))
    }
}
