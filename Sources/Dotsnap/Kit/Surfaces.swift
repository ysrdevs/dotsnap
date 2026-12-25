import AppKit
import IOSurface

/// Bitmaps the window server reads where they are, for a picture that is drawn again and again.
///
/// A `CGImage` handed to a layer is copied and turned into the screen's colours on the main thread, all of
/// it, each time. A surface that says which colours it holds is only pointed at, and the graphics chip turns
/// them. The pixels drawn are the same: the same bytes in the same order.
///
/// What is on the screen is never drawn into. macOS counts a surface as in use from the moment the change of
/// the layer that shows it is sent off until the window server is done with it, so one is drawn into again
/// only once it was seen in use and then seen let go. One that was never seen in use may still be waiting to
/// be sent: it is not used again. With none to spare a new one is made.
@MainActor
final class Surfaces {
    /// The one drawn last, which its layer shows or is about to show.
    private(set) var latest: IOSurface?
    /// Those drawn before it, each seen in use: the oldest first.
    private(set) var spares: [IOSurface] = []
    /// One on the screen, one on its way there and one to draw into.
    static let most = 3
    /// For checks: no surface can be had, as when memory is short.
    var refuses = false

    private static let tag = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList()

    /// As `Dots.bitmap`, into a surface. Nil when there is none to be had. What it returns has to be shown in
    /// place of the one before.
    func bitmap(size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> IOSurface? {
        let (width, height) = Dots.pixels(size, scale: scale)
        guard let surface = next(width: width, height: height), surface.lock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: [], seed: nil) }
        memset(surface.baseAddress, 0, surface.bytesPerRow * height)
        guard let context = Dots.context(width: width, height: height, scale: scale, memory: surface.baseAddress, bytesPerRow: surface.bytesPerRow) else { return nil }
        body(context)
        context.flush()
        latest = surface
        return surface
    }

    /// Keeps only the one on show.
    func rest() { spares = [] }

    /// Keeps none. The window server holds on to what it is still showing.
    func letGo() {
        latest = nil
        spares = []
    }

    /// A surface nobody is reading.
    private func next(width: Int, height: Int) -> IOSurface? {
        func fits(_ surface: IOSurface) -> Bool { surface.width == width && surface.height == height }
        spares.removeAll { !fits($0) }
        // Chosen before the one on show joins the others: that one is still on its layer.
        let free = refuses ? nil : spares.firstIndex { !$0.isInUse }.map { spares.remove(at: $0) }
        if let latest, fits(latest), latest.isInUse { spares.append(latest) }
        latest = nil
        spares.removeFirst(max(spares.count - (Self.most - 1), 0))
        if refuses { return nil }
        return free ?? Self.make(width: width, height: height)
    }

    private static func make(width: Int, height: Int) -> IOSurface? {
        guard let tag, let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32RGBA]) else { return nil }
        // Without its colours named, a surface is shown in the screen's own, which are others.
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, tag)
        return surface
    }

    /// For checks: a copy of what a surface holds.
    static func image(_ surface: IOSurface) -> CGImage? {
        guard surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return Dots.context(width: surface.width, height: surface.height, scale: 1, memory: surface.baseAddress, bytesPerRow: surface.bytesPerRow)?.makeImage()
    }
}
