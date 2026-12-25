import AppKit
import IOSurface

/// Pictures made of dots, drawn once into bitmaps and handed to layers.
///
/// Nothing here is drawn per frame: motion comes from layers the render server moves, with these pictures as
/// their contents or their masks.
enum Dots {
    /// A bitmap of `size` points at `scale`, drawn by `body` with the origin at the top left.
    static func bitmap(size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        let (width, height) = pixels(size, scale: scale)
        guard let context = context(width: width, height: height, scale: scale) else { return nil }
        body(context)
        return context.makeImage()
    }

    /// As `bitmap`, to the byte, into memory the window server reads where it is. A `CGImage` handed to a layer
    /// is copied and turned into the screen's colours on the main thread, all of it, each time. A surface that
    /// says which colours it holds is only pointed at, and the graphics chip turns them.
    ///
    /// Made for one drawing, and never drawn into once it is returned: nobody has to know who still reads it.
    /// Nil when there is none to be had.
    static func surface(size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> IOSurface? {
        let (width, height) = pixels(size, scale: scale)
        guard let tag = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList(),
              let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32RGBA])
        else { return nil }
        // Without its colours named, a surface is shown in the screen's own, which are others.
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, tag)
        guard surface.lock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: [], seed: nil) }
        memset(surface.baseAddress, 0, surface.bytesPerRow * height)
        guard let context = context(width: width, height: height, scale: scale, memory: surface.baseAddress, bytesPerRow: surface.bytesPerRow) else { return nil }
        body(context)
        context.flush()
        return surface
    }

    /// For checks: a copy of what a surface holds.
    static func image(_ surface: IOSurface) -> CGImage? {
        guard surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return context(width: surface.width, height: surface.height, scale: 1, memory: surface.baseAddress, bytesPerRow: surface.bytesPerRow)?.makeImage()
    }

    /// How many pixels a bitmap of `size` points at `scale` has.
    static func pixels(_ size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        (max(Int((size.width * scale).rounded(.up)), 1), max(Int((size.height * scale).rounded(.up)), 1))
    }

    /// What every bitmap is drawn in: sRGB, counted in points from the top left. In memory of its own, or in
    /// `memory` with rows of `bytesPerRow`.
    static func context(width: Int, height: Int, scale: CGFloat, memory: UnsafeMutableRawPointer? = nil, bytesPerRow: Int = 0) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: memory, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        return context
    }

    /// One dot of a grid: a disc where there are pixels enough for one, a square pixel where there are not.
    static func dot(_ context: CGContext, x: CGFloat, y: CGFloat, diameter: CGFloat, scale: CGFloat) {
        let rect = CGRect(x: x, y: y, width: diameter, height: diameter)
        if diameter * scale < 2.5 { context.fill(rect) } else { context.fillEllipse(in: rect) }
    }

    /// How big a dot is for a pitch: three quarters of it, and a whole pixel at least.
    static func diameter(pitch: CGFloat, scale: CGFloat) -> CGFloat {
        max((pitch * 0.75 * scale).rounded(), 1) / scale
    }

    /// Words on a dot display: the lit dots in `lit`, and every other dot of the grid in `unlit` when given.
    static func text(_ text: String, columns: Int, pitch: CGFloat, scale: CGFloat, lit: CGColor, unlit: CGColor?, align: Align = .centre) -> CGImage? {
        let size = CGSize(width: CGFloat(columns) * pitch, height: CGFloat(DotFont.height) * pitch)
        let diameter = diameter(pitch: pitch, scale: scale)
        let offset = (pitch - diameter) / 2
        let width = DotFont.columns(text)
        let start: Int
        switch align {
        case .left: start = 0
        case .centre: start = max((columns - width) / 2, 0)
        case .right: start = max(columns - width, 0)
        }
        var on = Set<Int>()
        for (index, character) in text.enumerated() {
            let rows = DotFont.rows(character)
            for (row, bits) in rows.enumerated() {
                for column in 0..<DotFont.width where bits & (1 << (DotFont.width - 1 - column)) != 0 {
                    let x = start + index * (DotFont.width + 1) + column
                    if x < columns { on.insert(row * columns + x) }
                }
            }
        }
        return bitmap(size: size, scale: scale) { context in
            for row in 0..<DotFont.height {
                for column in 0..<columns {
                    let isOn = on.contains(row * columns + column)
                    guard isOn || unlit != nil else { continue }
                    context.setFillColor(isOn ? lit : unlit!)
                    dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                }
            }
        }
    }

    enum Align { case left, centre, right }

    /// A grid of dots, `columns` by `rows`, every one in `color`. Used as a picture and as a mask.
    static func grid(columns: Int, rows: Int, pitch: CGFloat, scale: CGFloat, color: CGColor) -> CGImage? {
        let diameter = diameter(pitch: pitch, scale: scale)
        let offset = (pitch - diameter) / 2
        return bitmap(size: CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch), scale: scale) { context in
            context.setFillColor(color)
            for row in 0..<rows {
                for column in 0..<columns {
                    dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                }
            }
        }
    }

    /// A picture in dots: the rows of `glyph`, "#" lit in `color` and "." in `unlit` when given.
    static func glyph(_ glyph: [String], pitch: CGFloat, scale: CGFloat, color: CGColor, unlit: CGColor? = nil) -> CGImage? {
        let diameter = diameter(pitch: pitch, scale: scale)
        let offset = (pitch - diameter) / 2
        let size = glyphSize(glyph, pitch: pitch)
        return bitmap(size: size, scale: scale) { context in
            for (row, line) in glyph.enumerated() {
                for (column, character) in line.enumerated() {
                    let lit = character == "#"
                    guard lit || unlit != nil else { continue }
                    context.setFillColor(lit ? color : unlit!)
                    dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                }
            }
        }
    }

    static func glyphSize(_ glyph: [String], pitch: CGFloat) -> CGSize {
        CGSize(width: CGFloat(glyph.map(\.count).max() ?? 0) * pitch, height: CGFloat(glyph.count) * pitch)
    }

    /// The corners of a frame around one dot: what the app is, in dots.
    static let viewfinder = [
        "####.....####",
        "#...........#",
        "#...........#",
        "#...........#",
        ".............",
        ".....###.....",
        ".....###.....",
        ".....###.....",
        ".............",
        "#...........#",
        "#...........#",
        "#...........#",
        "####.....####",
    ]
}

/// A small dot display on a layer: a row of dots with words lit in it.
final class DotDisplayLayer: CALayer {
    private(set) var text = ""
    private var key = ""
    var columns = 53 { didSet { redraw() } }
    var pitch = Look.displayPitch { didSet { redraw() } }
    var lit = Look.accent { didSet { redraw() } }
    var unlit: RGB? = RGB(0xFFFFFF) { didSet { redraw() } }
    var unlitAlpha = 0.07
    var align = Dots.Align.centre

    override init() {
        super.init()
        contentsGravity = .resize
        magnificationFilter = .nearest
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    var size: CGSize { CGSize(width: CGFloat(columns) * pitch, height: CGFloat(DotFont.height) * pitch) }

    func set(_ text: String) {
        self.text = text
        redraw()
    }

    func redraw() {
        let scale = max(contentsScale, 1)
        let next = "\(text)|\(columns)|\(pitch)|\(scale)|\(lit)|\(String(describing: unlit))|\(align)"
        guard next != key else { return }
        key = next
        contents = Dots.text(text.uppercased(), columns: columns, pitch: pitch, scale: scale, lit: lit.cg(), unlit: unlit?.cg(unlitAlpha), align: align)
    }
}

extension NSImage {
    /// The picture as a bitmap at `scale`, drawn at its own size (or at `size` when given).
    func bitmap(scale: CGFloat, size: CGSize? = nil) -> CGImage? {
        let size = size ?? self.size
        guard size.width > 0, size.height > 0 else { return nil }
        return Dots.bitmap(size: size, scale: scale) { context in
            let graphics = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            self.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A symbol in one colour, as a picture ready for a layer.
    static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor, scale: CGFloat) -> CGImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight).applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)?.bitmap(scale: scale)
    }
}
