import AppKit
import ScreenCaptureKit

/// The one check that looks at the real screen: `Dotsnap --self-test screen --real-screen`, with DOTSNAP_HOME
/// set, started through `open` so macOS sees the app and not a terminal.
///
/// It puts up a small window of its own with four coloured squares, captures that window by itself and then
/// its screen with every other window left out, and looks at where the colours are. Nothing else of the Mac
/// is ever in a picture, and the pictures stay in the scratch home. With `--menus` it also opens a menu of its
/// own three times and waits for the user to choose the line in it, to see that a capture chosen from a menu
/// has no menu in it. With `--real-folder` it also asks macOS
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

    /// How many pixels of a picture are pink, as the square in the check's menu is, however faded.
    private static func pink(_ image: CGImage) -> Int {
        guard let bytes = image.bytes() else { return -1 }
        return stride(from: 0, to: bytes.count, by: 4).reduce(0) { count, at in
            let green = Int(bytes[at + 1]) + 16
            return count + (Int(bytes[at]) > green && Int(bytes[at + 2]) > green ? 1 : 0)
        }
    }

    /// With `--menus`: whether a menu of the app's own is gone from the picture a capture chosen in it takes.
    /// The menu has a pink square in it. It is looked for in a picture with every window of other apps left
    /// out: while the menu is open, where it must be, and at the moment the capture would begin.
    private static func menus(_ live: LiveScreen, on screen: ScreenInfo, over view: NSView, keeping kept: Set<UInt32>) async {
        let square = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { rect in
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let item = NSStatusBar.system.statusItem(withLength: 44)
        item.button?.image = NSImage(systemSymbolName: "checkmark.square", accessibilityDescription: nil)
        defer { NSStatusBar.system.removeStatusItem(item) }
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .milliseconds(700))

        /// Opens the menu, waits for the user to choose its line, and gives back what `look` sees at the moment
        /// a capture would begin. The line can be chosen once the open menu was looked at.
        func choose(_ what: String, open: @escaping (NSMenu) -> Void, look: @escaping () async throws -> CGImage) async -> CGImage? {
            var result: CGImage?, over = false
            let line = ActionItem("Choose this line with the pointer", enabled: false) {
                let start = CFAbsoluteTimeGetCurrent()
                Task { @MainActor in
                    let seen = MenuWatch.shared.seen
                    await MenuWatch.shared.gone()
                    print(String(format: "     %@: the capture begins %.0f ms after the choice, where it was %.0f before; the open menu was %@ in the list of windows", what, (CFAbsoluteTimeGetCurrent() - start) * 1000, MenuWait.longest * 1000, seen ? "seen" : "NOT seen"))
                    result = try? await look()
                    over = true
                }
            }
            line.image = square
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(line)
            // Not from here: an open menu holds up whoever opened it, and this has to go on meanwhile.
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { open(menu) } }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            for _ in 0..<600 where !MenuWatch.shared.isOpen { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(600))
            let shown = (try? await live.grab(screen, leavingOutAllBut: kept, ownStay: true)).map(pink) ?? 0
            check(shown > 100, "\(what): the open menu can be seen in a picture (\(shown) pink pixels)")
            line.isEnabled = true
            for _ in 0..<600 where !over { try? await Task.sleep(for: .milliseconds(100)) }
            if !over { menu.cancelTracking() }
            check(over, "\(what): its line was chosen, within a minute")
            return result
        }
        let bar: (NSMenu) -> Void = { menu in
            item.menu = menu
            item.button?.performClick(nil)
        }
        let own = { try await live.grab(screen, leavingOutAllBut: kept, ownStay: true) }
        let under: (NSMenu) -> Void = { $0.popUp(positioning: nil, at: CGPoint(x: 0, y: view.bounds.height + 8), in: view) }
        for (what, open) in [("a menu under a button", under), ("the menu bar item's menu", bar)] {
            let left = await choose(what, open: open, look: own).map(pink)
            check(left == 0, "\(what): nothing of it is in the picture (\(left ?? -1) pink pixels)")
        }
        // The item in the menu bar is lit while its menu is open. Only the place of the check's own is looked at.
        guard let place = item.button?.window?.frame, let primary = NSScreen.screens.first?.frame.height,
              screen.frame.contains(CGPoint(x: place.midX, y: primary - place.midY)) else {
            print("     the check's item in the menu bar is not on this screen, so its light was not looked at")
            return
        }
        let part = CGRect(x: place.minX - screen.frame.minX, y: primary - place.maxY - screen.frame.minY, width: place.width, height: place.height)
        let first = await choose("the menu bar item's light", open: bar) { try await live.grab(screen, part: part) }
        try? await Task.sleep(for: .seconds(1))
        let later = try? await live.grab(screen, part: part)
        guard let a = first?.bytes(), let b = later?.bytes(), a.count == b.count, !a.isEmpty else {
            check(false, "the menu bar item can be looked at")
            return
        }
        let apart = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } * 100 / a.count
        check(apart < 300, "the menu bar item is as dark in the picture as it is a second later (apart by \(Double(apart) / 100) of 255)")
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
        let id = window.screenNumber ?? 0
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

        // Pictures that share a list, as those of one capture do. The window waits a while, as it does while the
        // user is choosing, and is then made larger.
        do {
            let list = ScreenList(), known = WindowInfo(id: id, app: App.name, title: window.title, frame: frame)
            _ = try await live.grab(known, from: list)
            try? await Task.sleep(for: .seconds(2))
            let start = CFAbsoluteTimeGetCurrent()
            let shared = try await live.grab(known, from: list)
            let middle = CFAbsoluteTimeGetCurrent()
            let asked = list.asked
            let single = try await live.grab(known)
            print(String(format: "     the window from a list two seconds old: %.0f ms, with a list of its own: %.0f ms", (middle - start) * 1000, (CFAbsoluteTimeGetCurrent() - middle) * 1000))
            check(asked == 1, "a second picture of a window that stayed as it was takes no second list")
            check(shared.bytes() != nil && shared.bytes() == single.bytes(), "and is the same picture, pixel for pixel")
            let before = window.frame
            window.setFrame(CGRect(x: before.minX, y: before.minY - 60, width: before.width + 80, height: before.height + 60), display: true)
            try? await Task.sleep(for: .milliseconds(700))
            let larger = try await live.grab(known, from: list)
            check(list.asked == 2 && CGFloat(larger.width) == window.frame.width * screen.scale && CGFloat(larger.height) == window.frame.height * screen.scale, "a window that has grown since the list was made is captured at the size it has now")
            window.setFrame(before, display: true)
            try? await Task.sleep(for: .milliseconds(700))
        } catch {
            check(false, "pictures can share a list: \(error.localizedDescription)")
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
                let kept: Set<UInt32> = covered ? [id, backdrop.screenNumber ?? 0] : [id]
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
        if CommandLine.arguments.contains("--menus") { await menus(live, on: screen, over: content, keeping: [id, backdrop.screenNumber ?? 0]) }
        if CommandLine.arguments.contains("--real-folder") { await desktopFolder() }
        check(Library.shared.shots.isEmpty, "the check keeps nothing in a history")
        print("     pictures of the check's own window are in \(folder.path)")
        return SelfTest.finish()
    }
}
