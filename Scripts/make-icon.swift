// Draws the Dotsnap app icon: the dark squircle its sister apps share, with the four corners of a viewfinder in glowing dots around one large one.
//
// Usage: swift Scripts/make-icon.swift <out-dir> [--sheet <png>]
//   Writes <out-dir>/AppIcon.icns (16 to 512 points, each with its @2x, through an .iconset and iconutil) and,
//   beside <out-dir>, docs/icon.png (512 px).
//   --sheet writes the icon at 256, 64, 32 and 16 px on a light and a dark background instead, the small ones
//   enlarged, to judge it.
//
// Every size is drawn at that size from the same code. The small ones are not the large one shrunk: the dots
// sit on whole pixels and the corners lose dots where there is no room for them.
import AppKit

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}
guard arguments.count >= 2, !arguments[1].hasPrefix("--") else {
    print("usage: make-icon.swift <out-dir> [--sheet <png>]")
    exit(1)
}
let outDir = URL(fileURLWithPath: arguments[1])

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The app's dot colour, the deeper shade its glow falls off into, and the one dot of another colour that
/// every icon of the family has.
let violet: UInt32 = 0xA98BFF
let deep: UInt32 = 0x7A5AE0
let ember: UInt32 = 0xFF6B4A
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func drawBackground(_ ctx: CGContext, side s: CGFloat, rect: CGRect) {
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0x17152A))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let slate = CGGradient(colorsSpace: space, colors: [rgb(0x342F52), rgb(0x141224)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(slate, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    let top = CGPoint(x: rect.midX, y: rect.maxY)
    ctx.drawRadialGradient(sheen, startCenter: top, startRadius: 0, endCenter: top, endRadius: rect.width * 0.9, options: [])
    // The warmth the lit dots throw on the slate.
    let pool = CGGradient(colorsSpace: space, colors: [rgb(deep, 0.20), rgb(deep, 0.07), rgb(deep, 0)] as CFArray, locations: [0, 0.45, 1])!
    let middle = CGPoint(x: rect.midX, y: rect.midY)
    ctx.drawRadialGradient(pool, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: rect.width * 0.62, options: [])
    ctx.restoreGState()
}

/// A lit dot: a glow around it, and paler in the middle than at its rim.
func glowDot(_ ctx: CGContext, side s: CGFloat, center: CGPoint, radius: CGFloat, color: UInt32, level: CGFloat = 1, glow: Bool = true) {
    let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let small = s <= 32
    ctx.saveGState()
    if glow {
        ctx.setShadow(offset: .zero, blur: s * (small ? 0.03 : 0.06), color: rgb(color == violet ? deep : color, (small ? 0.55 : 0.95) * level))
    }
    ctx.setFillColor(rgb(color, level))
    if radius <= 1 { ctx.fill(disc) } else { ctx.fillEllipse(in: disc) }
    ctx.restoreGState()
    guard !small, level > 0.6 else { return }
    ctx.saveGState()
    ctx.addEllipse(in: disc)
    ctx.clip()
    let pale: UInt32 = color == violet ? 0xF1EAFF : 0xFFE6DA
    let rim: UInt32 = color == violet ? 0x8566E8 : 0xE2492A
    let shine = CGGradient(colorsSpace: space, colors: [rgb(pale, 1), rgb(pale, 0.62), rgb(color, 0), rgb(rim, 0.5)] as CFArray, locations: [0, 0.33, 0.78, 1])!
    ctx.drawRadialGradient(shine, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    ctx.restoreGState()
}

/// The four corners of a viewfinder in small dots around one large one. The large one is the dot of another
/// colour.
func draw(_ ctx: CGContext, side s: CGFloat) {
    let inset = max((s * 0.098).rounded(.down), 1)
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    drawBackground(ctx, side: s, rect: rect)
    let w = rect.width
    let centre = CGPoint(x: rect.midX, y: rect.midY)
    let tiny = s <= 16
    let small = s <= 32
    if tiny {
        // No room for dots: each corner is two short lines.
        ctx.setFillColor(rgb(violet, 0.95))
        for (dx, dy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] as [(CGFloat, CGFloat)] {
            let corner = CGPoint(x: centre.x + dx * 4.5, y: centre.y + dy * 4.5)
            ctx.fill(CGRect(x: dx < 0 ? corner.x - 0.5 : corner.x - 2.5, y: corner.y - 0.5, width: 3, height: 1))
            ctx.fill(CGRect(x: corner.x - 0.5, y: dy < 0 ? corner.y - 0.5 : corner.y - 2.5, width: 1, height: 3))
        }
        glowDot(ctx, side: s, center: centre, radius: 2, color: ember)
        return
    }
    // The dots sit on a grid: seven places across at full size, five where there is less room. A corner is
    // its own dot and the ones beside it along each side.
    let places = small ? 5 : 7
    let arm = small ? 1 : 2
    let reach = w * (small ? 0.30 : 0.305)
    let pitch = reach * 2 / CGFloat(places - 1)
    let radius = max(w * (small ? 0.062 : 0.047), 1)
    func place(_ column: Int, _ row: Int) -> CGPoint {
        var p = CGPoint(x: centre.x - reach + CGFloat(column) * pitch, y: centre.y - reach + CGFloat(row) * pitch)
        if s <= 64 { p = CGPoint(x: (p.x * 2).rounded() / 2, y: (p.y * 2).rounded() / 2) }
        return p
    }
    let last = places - 1
    for (column, row, across, down) in [(0, 0, 1, 1), (last, 0, -1, 1), (0, last, 1, -1), (last, last, -1, -1)] {
        glowDot(ctx, side: s, center: place(column, row), radius: radius, color: violet, level: small ? 0.95 : 1, glow: !small)
        for step in 1...arm {
            // The dots further from the corner are a little dimmer, as if the corner were the brightest.
            let level: CGFloat = small ? 0.95 : (step == 1 ? 1 : 0.82)
            glowDot(ctx, side: s, center: place(column + across * step, row), radius: radius, color: violet, level: level, glow: !small)
            glowDot(ctx, side: s, center: place(column, row + down * step), radius: radius, color: violet, level: level, glow: !small)
        }
    }
    glowDot(ctx, side: s, center: centre, radius: max(w * 0.13, 2), color: ember)
}

func render(pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx, side: CGFloat(pixels))
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try png.write(to: url) } catch { print("could not write \(url.path): \(error.localizedDescription)"); exit(1) }
}

if let sheet = option("--sheet") {
    let sizes = [(256, 1), (64, 2), (32, 4), (16, 6)]
    let gap = 28, pad = 30
    let cell = sizes.reduce(0) { $0 + $1.0 * $1.1 } + gap * (sizes.count - 1)
    let panel = cell + pad * 2
    let height = 256 + pad * 2
    let ctx = CGContext(data: nil, width: panel * 2, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .none
    for (half, hex) in [UInt32(0xE9ECF2), UInt32(0x1E1F22)].enumerated() {
        ctx.setFillColor(rgb(hex))
        ctx.fill(CGRect(x: half * panel, y: 0, width: panel, height: height))
        var x = half * panel + pad
        for (size, zoom) in sizes {
            ctx.draw(render(pixels: size), in: CGRect(x: x, y: pad, width: size * zoom, height: size * zoom))
            x += size * zoom + gap
        }
    }
    write(ctx.makeImage()!, to: URL(fileURLWithPath: sheet))
    print("wrote \(sheet)")
    exit(0)
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? FileManager.default.removeItem(at: iconset)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, size) in sizes {
    write(render(pixels: size), to: iconset.appendingPathComponent("\(name).png"))
}
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let icns = outDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
do { try iconutil.run() } catch { print("could not run iconutil: \(error.localizedDescription)"); exit(1) }
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    print("iconutil failed")
    exit(1)
}
let preview = outDir.deletingLastPathComponent().appendingPathComponent("docs/icon.png")
write(render(pixels: 512), to: preview)
print("wrote \(icns.path) and \(preview.path)")
