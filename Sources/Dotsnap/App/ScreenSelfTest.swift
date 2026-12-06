import AppKit
import ScreenCaptureKit

/// The one check that looks at the real screen: `Dotsnap --self-test screen --real-screen`, with DOTSNAP_HOME
/// set, started through `open` so macOS sees the app and not a terminal.
///
/// It puts up a small window of its own with four coloured squares, captures that window by itself and then
/// its screen with every other window left out, and looks at where the colours are. Nothing else of the Mac
/// is ever in a picture, and the pictures stay in the scratch home. With `--real-folder` it also asks macOS
/// about the Desktop folder, as the welcome page's button does. If macOS has not allowed captures yet, it asks, which
/// brings up macOS's own question: so it is only ever run with the user at the Mac.
@MainActor
enum ScreenSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }

    private static let colours: [RGB] = [RGB(0xFF453A), RGB(0x30D158), RGB(0x0A84FF), RGB(0xFFD60A)]
    private static let size = CGSize(width: 320, height: 200)

    private static func words(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width)) × \(Int(rect.height))"
    }

    /// The rectangle around everything in a picture that is neither dark nor clear, in pixels from its top left.
    private static func lit(_ image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, top = height, right = -1, bottom = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where data[row + x * 4] > 24 || data[row + x * 4 + 1] > 24 || data[row + x * 4 + 2] > 24 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        return right < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    /// With `--real-folder`: asks macOS about the Desktop folder the way the Allow button does, and says what
    /// it answered. The folder is only opened: no file in it is read, written or named.
    private static func desktopFolder() async {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        guard let place = FolderAccess.guarded(desktop) else {
            check(false, "the Desktop is a folder macOS guards")
            return
        }
        print("     asking macOS about the \(place.name) folder, and waiting for its answer")
        let start = CFAbsoluteTimeGetCurrent()
        let first = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: FolderAccess.reachable(place.root)) }
        }
        print(String(format: "     macOS said %@ after %.1f s", first ? "yes" : "no", CFAbsoluteTimeGetCurrent() - start))
        let begin = CFAbsoluteTimeGetCurrent()
        let again = FolderAccess.reachable(place.root)
        check(first == again && CFAbsoluteTimeGetCurrent() - begin < 0.5, "asked again, macOS gives the same answer at once, with no question")
    }

    static func run() async -> Int {
        guard App.realScreen, App.scratchHome != nil, let live = Screens.source as? LiveScreen else {
            print("The screen check needs DOTSNAP_HOME and --real-screen.")
            return 1
        }
        print("     allowed to capture the screen: \(Permission.state.rawValue)")
        if Permission.state != .granted {
            Permission.ask()
            print("     asked macOS. Waiting for the answer for up to two minutes.")
            for _ in 0..<240 where Permission.state != .granted { try? await Task.sleep(for: .milliseconds(500)) }
        }
        guard Permission.state == .granted else {
            print("     not allowed. If you switched it on, macOS wants the app opened again: run the check once more.")
            check(false, "macOS allows captures")
            return SelfTest.finish()
        }
        check(true, "macOS allows captures")

        let screens = live.screens()
        check(!screens.isEmpty && screens.allSatisfy { $0.frame.width > 0 && $0.scale >= 1 }, "the screens are found, with their sizes")
        print("     \(screens.count) screen(s); \(live.windows().count) window(s) of other apps on screen")
        check(screens.contains { $0.frame.insetBy(dx: -1, dy: -1).contains(live.pointer()) }, "the pointer is on one of them")

        // The check's own window: four squares of known colours under a title bar.
        guard let home = NSScreen.main, let screen = screens.first(where: { $0.id == (home.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }) else {
            check(false, "the main screen is among them")
            return SelfTest.finish()
        }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Dotsnap screen check"
        window.isReleasedWhenClosed = false
        let content = FlippedView(frame: CGRect(origin: .zero, size: size))
        content.wantsLayer = true
        for (index, colour) in colours.enumerated() {
            let square = CALayer.plain()
            square.backgroundColor = colour.cg()
            square.frame = CGRect(x: CGFloat(index % 2) * size.width / 2, y: CGFloat(index / 2) * size.height / 2, width: size.width / 2, height: size.height / 2)
            content.layer?.addSublayer(square)
        }
        window.contentView = content
        window.setFrameOrigin(CGPoint(x: home.frame.midX - size.width / 2, y: home.frame.midY - size.height / 2))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(900))

        let primary = NSScreen.screens.first?.frame.height ?? home.frame.height
        let frame = CGRect(x: window.frame.minX, y: primary - window.frame.maxY, width: window.frame.width, height: window.frame.height)
        let bar = window.frame.height - size.height
        let id = UInt32(window.windowNumber)
        let folder = App.home.appendingPathComponent("Screen", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func keep(_ image: CGImage, _ name: String) {
            try? PictureFile.data(image, format: .png, scale: Double(screen.scale))?.write(to: folder.appendingPathComponent(name))
        }
        /// Whether the four squares are where they should be, in a picture whose top left is the window's.
        func squares(_ image: CGImage, scale: CGFloat) -> Bool {
            var all = true
            for (index, colour) in colours.enumerated() {
                let x = Int((CGFloat(index % 2) * size.width / 2 + size.width / 4) * scale)
                let y = Int((bar + CGFloat(index / 2) * size.height / 2 + size.height / 4) * scale)
                let found = image.pixel(x, y)
                let ok = found?.near(colour, by: 28) == true
                if !ok { print("     square \(index + 1) at \(x),\(y) is \(String(describing: found)), wanted \(colour)") }
                all = all && ok
            }
            return all
        }

        // The window by itself.
        do {
            let start = CFAbsoluteTimeGetCurrent()
            let picture = try await live.grab(WindowInfo(id: id, app: App.name, title: window.title, frame: frame))
            print(String(format: "     the window alone: %d × %d pixels in %.0f ms", picture.width, picture.height, (CFAbsoluteTimeGetCurrent() - start) * 1000))
            keep(picture, "window.png")
            let scale = (CGFloat(picture.width) / frame.width).rounded()
            check(abs(CGFloat(picture.width) - frame.width * scale) <= 2 && abs(CGFloat(picture.height) - frame.height * scale) <= 2, "a window is captured at its own size in pixels")
            check(scale == screen.scale, "at the scale of the screen it is on")
            check(squares(picture, scale: scale), "its colours are where they are in the window")
            let corner = picture.pixel(0, 0)
            print("     the pixel outside its round corner: \(String(describing: corner))")
            check((corner?.a ?? 255) < 40, "it is clear outside its round corners, with no shadow of macOS's own")
            if let shadowed = Trim.shadowed(picture, scale: scale) {
                keep(shadowed, "window-shadow.png")
                check(shadowed.pixel(0, 0)?.a == 0, "the app's own shadow goes around it")
            }
        } catch {
            check(false, "a window is captured by itself: \(error.localizedDescription)")
        }

        // The window's screen the way a capture takes it, with every window but the check's own left out,
        // then cut out the way an area is. Twice: the window alone, and on a backdrop that covers the screen.
        // The whole picture is looked at and never kept: only the part under the check's own window is.
        let local = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let expected = CGRect(x: local.minX * screen.scale, y: local.minY * screen.scale, width: local.width * screen.scale, height: local.height * screen.scale)
        print("     the window is at \(Self.words(local)) points on a screen of \(Int(screen.frame.width)) × \(Int(screen.frame.height)) at \(screen.frame.origin), scale \(screen.scale)")
        // A second window of the check's own, just above the desktop picture and under everything else, so
        // that something covers the whole screen in the picture as the desktop does in a real capture.
        let backdrop = NSWindow(contentRect: home.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.backgroundColor = NSColor(srgbRed: 16 / 255, green: 16 / 255, blue: 16 / 255, alpha: 1)
        backdrop.ignoresMouseEvents = true
        backdrop.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        backdrop.collectionBehavior = [.stationary, .ignoresCycle]
        backdrop.setFrame(home.frame, display: true)
        defer { backdrop.orderOut(nil) }
        for (way, covered) in [("alone", false), ("on a backdrop", true)] {
            if covered, !backdrop.isVisible {
                backdrop.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(700))
            }
            do {
                let start = CFAbsoluteTimeGetCurrent()
                let kept: Set<UInt32> = covered ? [id, UInt32(backdrop.windowNumber)] : [id]
                let picture = try await live.grab(screen, leavingOutAllBut: kept)
                print(String(format: "     its screen, %@: %d × %d pixels in %.0f ms", way, picture.width, picture.height, (CFAbsoluteTimeGetCurrent() - start) * 1000))
                check(picture.width == Int((screen.frame.width * screen.scale).rounded()) && picture.height == Int((screen.frame.height * screen.scale).rounded()), "a screen is captured at every one of its pixels (\(way))")
                let found = lit(picture)
                print("     what is lit in it: \(found.map(Self.words) ?? "nothing"); the window should be at \(Self.words(expected)); a corner is \(String(describing: picture.pixel(8, picture.height - 8)))")
                check(found.map { expected.insetBy(dx: -3, dy: -3).contains($0) } == true, "nothing but the check's window is in the picture (\(way))")
                if let part = Trim.crop(picture, to: local, scale: screen.scale) {
                    if covered { keep(part, "area.png") }
                    check(part.width == Int(local.width * screen.scale) && part.height == Int(local.height * screen.scale), "an area cut from it is the pixels under it (\(way))")
                    check(squares(part, scale: screen.scale), "a place on the screen is the same place in the picture (\(way))")
                } else {
                    check(false, "an area can be cut from it (\(way))")
                }
            } catch {
                check(false, "a screen is captured (\(way)): \(error.localizedDescription)")
            }
        }
        if CommandLine.arguments.contains("--real-folder") { await desktopFolder() }
        check(Library.shared.shots.isEmpty, "the check keeps nothing in a history")
        print("     pictures of the check's own window are in \(folder.path)")
        return SelfTest.finish()
    }
}
