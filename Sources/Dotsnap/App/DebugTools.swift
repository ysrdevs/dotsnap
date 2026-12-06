import AppKit

/// Ways to look at the app and check it without touching it by hand: pictures of a made-up Mac written to
/// files, and checks that run inside the app and print what they found.
///
///     DOTSNAP_HOME=<scratch> DOTSNAP_SCALE=2 DOTSNAP_STILL=1 DOTSNAP_DEMO=editor DOTSNAP_CAPTURE=out.png Dotsnap
///     DOTSNAP_HOME=<scratch> Dotsnap --self-test core
///
/// Pictures and checks refuse to run without DOTSNAP_HOME, so they can never change the real settings, and in
/// a scratch home the app shows a made-up screen and never looks at the Mac's own.
@MainActor
enum DebugTools {
    /// True when this run is a picture or a check, not the app proper.
    static func runIfAsked() -> Bool {
        let arguments = CommandLine.arguments
        if UpdateDebug.runIfAsked() { return true }
        let wantsTest = arguments.firstIndex(of: "--self-test").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let capture = App.environment["DOTSNAP_CAPTURE"]
        let icon = App.environment["DOTSNAP_CAPTURE_ICON"]
        guard wantsTest != nil || capture != nil || icon != nil else { return false }
        guard App.scratchHome != nil else {
            print("Set DOTSNAP_HOME to a scratch folder first.")
            exit(2)
        }
        if let wantsTest {
            Task { @MainActor in
                let failed = await SelfTest.run(wantsTest)
                exit(failed == 0 ? 0 : 1)
            }
        } else if let icon {
            let ok = Capture.writeMenuBarIcon(to: icon)
            print(ok ? "CAPTURE \(icon)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        } else if let capture {
            DispatchQueue.main.async { captureDemo(to: capture) }
        }
        return true
    }

    private static func captureDemo(to path: String) {
        let view = Demo.stage()
        let wait = Double(App.environment["DOTSNAP_CAPTURE_DELAY"] ?? "") ?? 0.6
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            let ok: Bool
            if let made = (view as? PictureView)?.picture {
                // A picture put together by the scene is written as it is.
                ok = Capture.png(made, scale: 2, to: path)
            } else {
                view.layoutSubtreeIfNeeded()
                // The window alone gets a backdrop; a whole made-up screen is its own.
                let plain = App.environment["DOTSNAP_BACKDROP"] == "none" || !(view is RootView)
                ok = Capture.write(view, to: path, backdrop: !plain)
            }
            Library.shared.flush()
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }
}

/// Pictures of views, taken from the views themselves. Nothing here looks at the screen.
@MainActor
enum Capture {
    /// The view as a bitmap at the capture scale.
    static func image(of view: NSView) -> CGImage? {
        let scale = Look.fixedScale ?? 2
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    /// Writes the view as a PNG: on its own, or as a window with its three buttons and its shadow on a backdrop.
    static func write(_ view: NSView, to path: String, backdrop: Bool, margin: CGFloat = 56) -> Bool {
        guard let image = image(of: view) else { return false }
        let scale = Look.fixedScale ?? 2
        var result = image
        if backdrop {
            let radius: CGFloat = 12
            let size = CGSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2)
            guard let composed = Dots.bitmap(size: size, scale: scale, { context in
                let colors: [UInt32] = [0x1A1436, 0x2C2260, 0x4B3A8E]
                let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { RGB($0).cg() } as CFArray, locations: nil)!
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                let rect = CGRect(x: margin, y: margin - 6, width: view.bounds.width, height: view.bounds.height)
                let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -16 * scale), blur: 34 * scale, color: NSColor.black.withAlphaComponent(0.55).cgColor)
                context.setFillColor(Look.card.cg())
                context.addPath(shape)
                context.fillPath()
                context.restoreGState()
                context.saveGState()
                context.addPath(shape)
                context.clip()
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
                // The window's three buttons, which belong to the window and not to the view.
                for (index, color) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
                    context.setFillColor(RGB(UInt32(color)).cg())
                    context.fillEllipse(in: CGRect(x: rect.minX + 20 + CGFloat(index) * 20, y: rect.minY + 20, width: 12, height: 12))
                }
                context.setStrokeColor(RGB.white.cg(0.14))
                context.setLineWidth(1)
                context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.strokePath()
            }) else { return false }
            result = composed
        }
        return png(result, scale: scale, to: path)
    }

    /// The menu bar item's picture in one colour.
    static func menuBarIcon(scale: CGFloat, ink: CGColor) -> CGImage? {
        let icon = StatusItemController.icon()
        guard let mask = icon.bitmap(scale: scale) else { return nil }
        return Dots.bitmap(size: icon.size, scale: scale) { context in
            let rect = CGRect(origin: .zero, size: icon.size)
            context.clip(to: rect, mask: mask)
            context.setFillColor(ink)
            context.fill(rect)
        }
    }

    /// The menu bar item much enlarged, dark on light and light on dark, to judge its shape.
    static func writeMenuBarIcon(to path: String) -> Bool {
        let size = CGSize(width: 260, height: 130)
        guard let image = Dots.bitmap(size: size, scale: 2, { context in
            for (index, pair) in [(RGB(0xE8E8EA), RGB.black), (RGB(0x26262A), RGB.white)].enumerated() {
                let x = CGFloat(index) * 130
                context.setFillColor(pair.0.cg())
                context.fill(CGRect(x: x, y: 0, width: 130, height: 130))
                if let large = menuBarIcon(scale: 10, ink: pair.1.cg(0.9)) {
                    context.saveGState()
                    context.translateBy(x: x + 20, y: 20 + 90)
                    context.scaleBy(x: 1, y: -1)
                    context.interpolationQuality = .none
                    context.draw(large, in: CGRect(x: 0, y: 0, width: 90, height: 90))
                    context.restoreGState()
                }
                if let small = menuBarIcon(scale: 2, ink: pair.1.cg(0.9)) {
                    context.saveGState()
                    context.translateBy(x: x + 108, y: 4 + 18)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(small, in: CGRect(x: 0, y: 0, width: 18, height: 18))
                    context.restoreGState()
                }
            }
        }) else { return false }
        return png(image, scale: 2, to: path)
    }

    static func png(_ image: CGImage, scale: CGFloat, to path: String) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}
