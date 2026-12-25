import AppKit
import Carbon.HIToolbox
import os
import zlib

/// The checks of everything but updates, on a made-up Mac: `Dotsnap --self-test core`, with DOTSNAP_HOME set.
///
/// Nothing here looks at the real screen, takes a key from the Mac, touches the clipboard or asks macOS
/// anything. The last checks say so by counting.
@MainActor
enum CoreSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }

    // MARK: Helpers

    /// A picture's pixels, read once.
    private struct Pixels {
        let width: Int, height: Int
        let bytes: [UInt8]

        init?(_ image: CGImage?) {
            guard let image, let bytes = image.bytes() else { return nil }
            width = image.width
            height = image.height
            self.bytes = bytes
        }

        subscript(x: Int, y: Int) -> Pixel {
            guard x >= 0, y >= 0, x < width, y < height else { return Pixel(r: -1, g: -1, b: -1, a: -1) }
            let at = (y * width + x) * 4
            return Pixel(r: Int(bytes[at]), g: Int(bytes[at + 1]), b: Int(bytes[at + 2]), a: Int(bytes[at + 3]))
        }
    }

    /// A plain picture, or one of upright black and white stripes two pixels wide.
    private static func plain(_ width: Int, _ height: Int, _ colour: RGB = .white, stripes: Bool = false) -> CGImage {
        Dots.bitmap(size: CGSize(width: width, height: height), scale: 1) { context in
            context.setFillColor(colour.cg())
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard stripes else { return }
            context.setFillColor(RGB.black.cg())
            for x in stride(from: 0, to: width, by: 4) { context.fill(CGRect(x: x, y: 0, width: 2, height: height)) }
        }!
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    /// Waits for something to become true, for two seconds at most.
    @discardableResult
    private static func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// Starts a capture that has to be chosen, does `act` on the screen's overlay, and waits for the result.
    private static func choose(_ mode: CaptureMode, _ act: (OverlayView) -> Void) async -> Shot? {
        let task = Task { @MainActor in await Capturer.run(mode) }
        await until { OverlayController.shared.isOpen }
        if let view = OverlayController.shared.views.first { act(view) }
        return await task.value
    }

    private static func near(_ a: CGPoint, _ b: CGPoint, _ slack: CGFloat = 1.5) -> Bool {
        abs(a.x - b.x) <= slack && abs(a.y - b.y) <= slack
    }

    /// The room the history's files take, added up here and now.
    private static func folderBytes() -> Int64 {
        let folder = Library.shared.folder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.reduce(0) { sum, name in
            let facts = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return sum + ((facts?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// A large picture of noise, which takes a good while to pack.
    private static func noise(_ width: Int, _ height: Int, seed: UInt32) -> CGImage {
        var state = seed
        let bytes = Data((0..<width * height * 4).map { _ in
            state ^= state << 13; state ^= state >> 17; state ^= state << 5
            return UInt8(truncatingIfNeeded: state)
        })
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    private static func clipboardSize() -> CGSize? {
        guard let data = Clipboard.board.data(forType: .png), let rep = NSBitmapImageRep(data: data) else { return nil }
        return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    private static var source: MadeUpScreen? { Screens.source as? MadeUpScreen }

    // MARK: The run

    static func run() async -> Int {
        guard App.scratchHome != nil, source != nil else {
            print("The core checks need DOTSNAP_HOME and the made-up screen.")
            return 1
        }
        kit()
        wellOfDots()
        check(!Preferences.shared.welcomed && AppDelegate.firstPane == .welcome, "a new home has not been welcomed yet: the window opens on the welcome page")
        shortcuts()
        geometry()
        ownPixels()
        madeUpScreen()
        await captures()
        await captureButton()
        await screenLetGo()
        await history()
        marks()
        arrows()
        files()
        packer()
        editorModel()
        canvas()
        await closer()
        pins()
        await card()
        windowAndSettings()
        await list()
        await room()
        welcome()
        await about()
        await permission()
        timing()
        await firstMark()
        nothingAsked()
        return SelfTest.finish()
    }

    // MARK: Kit and settings

    private static func kit() {
        check(Preferences.shared.accent == .violet, "the dots are violet until another colour is chosen")
        check(Look.accent == RGB(0xA98BFF), "violet is A98BFF")
        check(Accent.allCases.count == 6 && Accent.allCases.first == .violet, "six colours, violet first")
        check(DotFont.columns("1416 × 1016") <= 78, "the largest size a capture has fits the display over the picture")
        let words = Dots.text("COPIED", columns: 41, pitch: 2, scale: 2, lit: RGB.white.cg(), unlit: nil)
        check(words?.width == 164 && words?.height == 28, "a dot display is as many pixels as its dots need")
        let preferences = Preferences.shared
        check(preferences.copiesAfterCapture && !preferences.savesAfterCapture && preferences.showsCard && preferences.windowShadow, "a new capture is copied and shown in the corner, not saved, and a window keeps its shadow")
        check(preferences.format == .png && preferences.historyLimit == 50, "PNG, and the last 50 captures, to begin with")
        check(preferences.saveFolder.path.hasPrefix(App.home.path), "a scratch home saves into itself, never onto the Desktop")
        check(Clipboard.board.name != NSPasteboard.general.name, "a scratch home copies to a clipboard of its own")
        preferences.format = .jpeg
        check(Preferences.shared.format == .jpeg, "a choice is kept at once")
        preferences.format = .png
        let kept = (try? Data(contentsOf: App.home.appendingPathComponent("settings.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        check(kept?["format"] as? String == "png", "settings of a scratch home are a file in it")
    }

    /// The dots behind the picture, against the same field drawn whole.
    private static func wellOfDots() {
        let field = DotFieldLayer(), canvas = CALayer.plain(), whole = CALayer.plain()
        canvas.isGeometryFlipped = true
        whole.contentsGravity = .topLeft
        /// Whether both come out the same at a size, on ground with colour in it, and whether there were dots.
        func same(_ size: CGSize, _ scale: CGFloat) -> Bool {
            let bounds = CGRect(origin: .zero, size: size)
            func seen(_ layer: CALayer) -> [UInt8]? {
                Dots.bitmap(size: size, scale: scale) { context in
                    context.setFillColor(Look.well.cg())
                    context.fill(bounds)
                    context.clip(to: bounds)
                    layer.render(in: context)
                }?.bytes()
            }
            withoutAnimation {
                field.fill(bounds, scale: scale)
                whole.frame = bounds
                whole.contentsScale = scale
                whole.contents = Dots.field(size: size, pitch: 10, scale: scale, color: RGB.white.cg(0.04))
                canvas.frame = bounds
            }
            canvas.sublayers = [field]
            let made = seen(canvas)
            canvas.sublayers = [whole]
            let drawn = seen(canvas)
            guard let made, let drawn else { return false }
            return made == drawn && (size.width < 20 || size.height < 20 || Set(drawn).count > 6)
        }
        let sizes = [(884, 580), (877, 575), (640, 320), (641, 319), (1300, 900), (7, 5), (333, 1001), (330, 960), (885, 581)].map { CGSize(width: $0.0, height: $0.1) }
        for scale in [1, 2] as [CGFloat] {
            check(sizes.allSatisfy { same($0, scale) }, "the dots of the well are to the pixel the field drawn whole, at \(Int(scale))x and any size")
        }
        check(same(CGSize(width: 884.5, height: 580.5), 2), "and at half a point")
        let tile = field.sublayers?.first?.contents as AnyObject?, count = field.sublayers?.count
        check(tile != nil && field.contents == nil, "they are one small picture, repeated")
        withoutAnimation { for step in 1...200 { field.fill(CGRect(x: 0, y: 0, width: 884 - step, height: 580 - step), scale: 2) } }
        check(field.sublayers?.count == count && field.sublayers?.allSatisfy { ($0.contents as AnyObject?) === tile } == true, "a window being resized draws none of them again")
        check(same(CGSize(width: 884, height: 580), 1) && field.sublayers?.first?.contents as AnyObject? !== tile, "a screen of another kind has dots of its own")
        check(same(CGSize(width: 884, height: 580), 1.5) && field.sublayers == nil && same(CGSize(width: 884, height: 580), 2) && field.contents == nil, "at a scale where a dot is no whole number of pixels the field is drawn whole, and is right again after")
    }

    private static func shortcuts() {
        check(CaptureMode.area.defaultShortcut.words == "⇧⌘2", "an area is Shift Command 2")
        check(CaptureMode.window.defaultShortcut.words == "⌥⇧⌘2", "a window is Option Shift Command 2")
        check(CaptureMode.screen.defaultShortcut.words == "⇧⌘1", "the whole screen is Shift Command 1")
        let made = Shortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: [.control, .command, .capsLock])
        check(Shortcut(saved: made.saved) == made && made.words == "⌃⌘K", "a shortcut reads back as it was kept, without the keys that do not count")
        check(Shortcut(saved: "") == nil && Shortcut(saved: "x:y") == nil && Shortcut(saved: "99999999999:0") == nil, "an empty or broken entry is no shortcut")
        check(!Shortcut(keyCode: 0, modifiers: [.shift]).isUsable && !Shortcut(keyCode: 0, modifiers: []).isUsable, "a bare key, or one with Shift alone, is not a shortcut")
        check(made.menuKey == "k" && Shortcut(keyCode: UInt32(kVK_F5), modifiers: [.command]).menuKey == nil, "a menu shows the key when it is one letter")
        check(made.carbonModifiers == UInt32(cmdKey | controlKey), "the modifier keys as the system's table counts them")
        check(EmptyPane.dotWords(CaptureMode.area.defaultShortcut) == "SHIFT CMD 2" && EmptyPane.dotWords(nil) == "NO KEYS", "a shortcut in dots is written in words")

        Hotkeys.apply()
        check(CaptureMode.allCases.allSatisfy { Hotkeys.standing[$0] == .on }, "all three shortcuts are taken up")
        check(Hotkeys.pretended.count == 3 && Hotkeys.held == 0, "in a scratch home they are only written down: macOS holds none")
        check(Hotkeys.shortcut(for: .area) == CaptureMode.area.defaultShortcut, "a working shortcut is the one the menus show")

        var fired: [CaptureMode] = []
        let wired = Hotkeys.fire
        Hotkeys.fire = { fired.append($0) }
        Hotkeys.pressed(0); Hotkeys.pressed(1); Hotkeys.pressed(2); Hotkeys.pressed(9)
        check(fired == [.area, .window, .screen], "each shortcut starts its own way to capture, and an unknown one nothing")
        Hotkeys.paused = true
        Hotkeys.pressed(0)
        check(fired.count == 3, "shortcuts are quiet while one is being typed into a field")
        Hotkeys.paused = false
        Hotkeys.fire = wired

        Hotkeys.set(CaptureMode.area.defaultShortcut, for: .window)
        check(Hotkeys.standing[.area] == .on && Hotkeys.standing[.window] == .taken, "the same keys twice: the first way keeps them")
        Hotkeys.set(CaptureMode.window.defaultShortcut, for: .window)
        Hotkeys.pretendTaken = [CaptureMode.screen.defaultShortcut]
        Hotkeys.apply()
        check(Hotkeys.standing[.screen] == .taken && Hotkeys.shortcut(for: .screen) == nil, "keys another app has are said to be taken, and no menu shows them")
        Hotkeys.pretendTaken = []
        Hotkeys.set(nil, for: .screen)
        check(Hotkeys.standing[.screen] == Hotkeys.Standing.none && (Preferences.shared.shortcuts[.screen] ?? nil) == nil, "a shortcut can be taken away, and stays away")
        Hotkeys.set(CaptureMode.screen.defaultShortcut, for: .screen)
        check(Hotkeys.standing[.screen] == .on, "and given back")

        // The field in the settings, typed into.
        let field = ShortcutField(.area)
        check(field.words == "⇧⌘2", "a shortcut's field shows its keys")
        check(!field.press(keyCode: 40, modifiers: [.command]), "a field that is not waiting takes no keys")
        field.begin()
        check(field.recording && Hotkeys.paused && field.words == "Press the keys", "a clicked field waits for keys")
        check(field.press(keyCode: UInt16(kVK_ANSI_K), modifiers: [.shift]) && field.recording, "a key with Shift alone is not taken")
        check(field.press(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option]) && !field.recording, "a key with Control and Option is")
        check(Hotkeys.shortcut(for: .area)?.words == "⌃⌥K" && !Hotkeys.paused, "the new shortcut works at once")
        field.begin()
        _ = field.press(keyCode: 53, modifiers: [])
        check(!field.recording && Hotkeys.shortcut(for: .area)?.words == "⌃⌥K", "Escape leaves the shortcut as it was")
        field.begin()
        _ = field.press(keyCode: 51, modifiers: [])
        check(Hotkeys.standing[.area] == Hotkeys.Standing.none && field.words == "None", "Delete takes the shortcut away")
        field.take(CaptureMode.area.defaultShortcut)
        check(Hotkeys.shortcut(for: .area) == CaptureMode.area.defaultShortcut, "the defaults are back for the rest of the checks")
        let items = Sidebar.newItems()
        check(items.map(\.title) == ["Capture Area", "Capture Window", "Capture Whole Screen"], "the three ways to capture, by name")
        check(items.map(\.keyEquivalent) == ["2", "2", "1"] && items[1].keyEquivalentModifierMask == [.option, .shift, .command], "each with its shortcut beside it")
    }

    private static func geometry() {
        check(Trim.pixelRect(CGRect(x: 10.2, y: 5.6, width: 20.3, height: 10.1), scale: 2) == CGRect(x: 20, y: 11, width: 41, height: 21), "an area grows to the whole pixels it touches")
        let picture = plain(200, 100)
        check(Trim.crop(picture, to: CGRect(x: 10, y: 10, width: 30, height: 20), scale: 2).map { $0.width == 60 && $0.height == 40 } == true, "a crop is as many pixels as its points times the scale")
        check(Trim.crop(picture, to: CGRect(x: 90, y: 40, width: 50, height: 50), scale: 2).map { $0.width == 20 && $0.height == 20 } == true, "a crop stops at the picture's edge")
        check(Trim.crop(picture, to: CGRect(x: 500, y: 500, width: 10, height: 10), scale: 2) == nil, "a crop outside the picture is nothing")
        let two = [ScreenInfo(id: 1, name: "A", frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 2), ScreenInfo(id: 2, name: "B", frame: CGRect(x: 100, y: 0, width: 100, height: 100), scale: 1)]
        check(Screens.screen(at: CGPoint(x: 150, y: 50), among: two)?.id == 2 && Screens.screen(at: CGPoint(x: 900, y: 50), among: two)?.id == 1, "the pointer's screen is found, or the first one")
        check(OverlayView.sizeWords(CGRect(x: 0, y: 0, width: 320, height: 200), scale: 2) == "640 × 400", "the size beside a choice is in the capture's pixels")
        let shadowed = Trim.shadowed(plain(200, 100), scale: 2)
        check(shadowed.map { $0.width == 200 + Int(Trim.shadowSide * 4) && $0.height == 100 + Int((Trim.shadowTop + Trim.shadowBottom) * 2) } == true, "a window's shadow adds a margin around it")
        if let pixels = Pixels(shadowed) {
            check(pixels[0, 0].a == 0 && pixels[Int(Trim.shadowSide * 2) + 5, Int(Trim.shadowTop * 2) + 5].near(.white), "the margin is clear at its corner and the window is whole inside it")
            check(pixels[pixels.width / 2, pixels.height - Int(Trim.shadowBottom * 2) + 12].a > 20, "the shadow is darkest under the window")
        } else {
            check(false, "a shadowed window can be read")
        }
    }

    /// The bytes of a picture's own pixels, row by row, without what pads a row.
    private static func raw(_ image: CGImage) -> [UInt8] {
        guard let data = image.dataProvider?.data as Data? else { return [] }
        let row = image.width * image.bitsPerPixel / 8
        guard data.count >= (image.height - 1) * image.bytesPerRow + row else { return [] }
        return (0..<image.height).flatMap { data[$0 * image.bytesPerRow..<$0 * image.bytesPerRow + row] }
    }

    /// An area has pixels of its own, the very ones under it, in every kind of picture a screen may come as.
    private static func ownPixels() {
        let width = 203, height = 97
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!, wide = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let measured = CGColorSpace(calibratedRGBWhitePoint: [0.95, 1, 1.08], blackPoint: [0, 0, 0], gamma: [2.1, 2.2, 2.3], matrix: [0.45, 0.24, 0.02, 0.34, 0.68, 0.12, 0.16, 0.08, 0.92])
        // A display's own profile, as macOS hands it over.
        let display = (measured?.copyICCData()).flatMap { CGColorSpace(iccData: $0) } ?? p3
        let little = CGBitmapInfo.byteOrder32Little.rawValue, half = CGBitmapInfo.byteOrder16Little.rawValue | CGBitmapInfo.floatComponents.rawValue
        /// `owns` is false for a kind that cannot be drawn into: it stays the part it was.
        let kinds: [(name: String, space: CGColorSpace, bits: Int, pixel: Int, info: UInt32, owns: Bool)] = [
            ("sRGB", CGColorSpace(name: CGColorSpace.sRGB)!, 8, 32, CGImageAlphaInfo.premultipliedLast.rawValue, true),
            ("Display P3, blue first", p3, 8, 32, CGImageAlphaInfo.premultipliedFirst.rawValue | little, true),
            ("a display's own profile, blue first", display, 8, 32, CGImageAlphaInfo.premultipliedFirst.rawValue | little, true),
            ("no alpha, blue first", display, 8, 32, CGImageAlphaInfo.noneSkipFirst.rawValue | little, true),
            ("no alpha, red first", p3, 8, 32, CGImageAlphaInfo.noneSkipLast.rawValue, true),
            ("16 bits", p3, 16, 64, CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue, true),
            ("half floats brighter than white", wide, 16, 64, CGImageAlphaInfo.premultipliedLast.rawValue | half, true),
            ("grey", CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, 8, 8, CGImageAlphaInfo.none.rawValue, true),
            ("alpha kept apart", p3, 8, 32, CGImageAlphaInfo.last.rawValue, false),
            ("three bytes to a pixel", p3, 8, 24, CGImageAlphaInfo.none.rawValue, false),
        ]
        for kind in kinds {
            let size = kind.pixel / 8, row = width * size + 40
            var data = Data(count: row * height), seed: UInt32 = 77
            func next() -> UInt32 { seed = seed &* 1_664_525 &+ 1_013_904_223; return seed >> 8 }
            data.withUnsafeMutableBytes { bytes in
                // Four values to a pixel, the last of them alpha in memory in every kind here that has it.
                for at in stride(from: 0, to: bytes.count - 7, by: size == 8 ? 8 : 4) {
                    if size != 8 {
                        let alpha = at % 12 == 0 ? 255 : next() & 255
                        for i in 0..<4 { bytes[at + i] = UInt8(i == 3 ? alpha : (next() & 255) * alpha / 255) }
                    } else if kind.info & CGBitmapInfo.floatComponents.rawValue != 0 {
                        for i in 0..<4 { bytes.storeBytes(of: i == 3 ? 1 : Float16(next() & 4095) / 1024, toByteOffset: at + i * 2, as: Float16.self) }
                    } else {
                        let alpha = next() & 65_535
                        for i in 0..<4 { bytes.storeBytes(of: UInt16(i == 3 ? alpha : UInt32(UInt64(next() & 65_535) * UInt64(alpha) / 65_535)), toByteOffset: at + i * 2, as: UInt16.self) }
                    }
                }
            }
            guard let provider = CGDataProvider(data: data as CFData),
                  let screen = CGImage(width: width, height: height, bitsPerComponent: kind.bits, bitsPerPixel: kind.pixel, bytesPerRow: row, space: kind.space, bitmapInfo: CGBitmapInfo(rawValue: kind.info), provider: provider, decode: nil, shouldInterpolate: false, intent: .perceptual) else {
                check(false, "a picture in \(kind.name) can be made")
                continue
            }
            // In the middle, at each corner, along two edges, and a single pixel.
            let areas = [(31, 17, 101, 53), (0, 0, 40, 30), (163, 0, 40, 30), (0, 67, 40, 30), (163, 67, 40, 30), (0, 9, 203, 1), (7, 0, 1, 97), (202, 96, 1, 1)]
            var same = true, alike = true, own = true
            for (x, y, w, h) in areas {
                guard let part = Trim.crop(screen, to: CGRect(x: x, y: y, width: w, height: h), scale: 1), let cut = screen.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else { same = false; continue }
                if kind.owns {
                    same = same && raw(part) == (y..<y + h).flatMap { data[$0 * row + x * size..<$0 * row + (x + w) * size] }
                } else {
                    same = same && part.bytes() == cut.bytes()
                }
                alike = alike && part.width == w && part.height == h && part.colorSpace == cut.colorSpace && part.bitmapInfo == cut.bitmapInfo && part.bitsPerComponent == cut.bitsPerComponent
                    && part.bitsPerPixel == cut.bitsPerPixel && part.shouldInterpolate == cut.shouldInterpolate && part.renderingIntent == cut.renderingIntent
                    && PictureFile.data(part, format: .png, scale: 2) == PictureFile.data(cut, format: .png, scale: 2)
                own = own && (part.dataProvider?.data as Data?).map { $0.count <= part.bytesPerRow * h && $0.count < data.count } == true
            }
            check(same, "\(kind.name): an area is the very pixels under it, at every edge")
            check(alike, "\(kind.name): and keeps the kind of picture it was, to the bytes of its file")
            if kind.owns { check(own, "\(kind.name): and holds no more than itself") }
            check(Trim.crop(screen, to: CGRect(x: 0, y: 0, width: width, height: height), scale: 1) === screen, "\(kind.name): an area that is the whole screen is the screen's picture")
        }
        // Brighter than its colour space says by itself: the light it was given stays with it.
        if #available(macOS 15, *), let space = CGColorSpace(name: CGColorSpace.displayP3_PQ) {
            var data = Data(count: 64 * 40 * 8)
            data.withUnsafeMutableBytes { for i in 0..<64 * 40 * 4 { $0.storeBytes(of: i % 4 == 3 ? 1 : Float16(i % 997) / 997, toByteOffset: i * 2, as: Float16.self) } }
            let bright = CGDataProvider(data: data as CFData).flatMap {
                CGImage(headroom: 8, width: 64, height: 40, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: 512, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | half), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            let part = bright.flatMap { Trim.crop($0, to: CGRect(x: 0, y: 0, width: 32, height: 40), scale: 1) }
            check(part?.contentHeadroom == 8 && part.map { raw($0) == (0..<40).flatMap { data[$0 * 512..<$0 * 512 + 256] } } == true, "an area of a picture brighter than white keeps its light and its pixels")
        }
    }

    private static func madeUpScreen() {
        let screen = MadeUpScreen()
        let whole = screen.whole()
        check(whole.width == 2880 && whole.height == 1800, "the made-up screen is 1440 by 900 points at two pixels a point")
        let patch = MadeUpScreen.patch
        check(whole.pixel(Int(patch.midX * 2), Int(patch.midY * 2))?.near(MadeUpScreen.patchColour) == true, "its chart has the plain patch the checks measure")
        let charts = screen.picture(of: MadeUpScreen.charts)
        check(charts.width == 1280 && charts.height == 860, "a made-up window is its own size in pixels")
        check(charts.pixel(0, 0)?.a == 0 && charts.pixel(86, 172)?.near(MadeUpScreen.patchColour) == true, "it is clear outside its round corners")
        check(screen.windows().first == MadeUpScreen.browser, "the front window comes first")
        check(screen.grabs == 0, "drawing a picture is not taking one")
    }

    // MARK: Capturing

    private static func captures() async {
        guard let source else { return }
        let library = Library.shared
        check(library.shots.isEmpty, "a new home has no captures")
        check(Permission.state == .granted, "the made-up Mac allows captures")
        MainWindow.shared.close()

        // The whole screen.
        var announced: [Shot] = []
        let wired = Capturer.taken
        Capturer.taken = { shot, screen in announced.append(shot); wired(shot, screen) }
        let whole = await Capturer.run(.screen)
        check(whole?.mode == .screen && whole?.width == 2880 && whole?.height == 1800 && whole?.scale == 2, "the whole screen is captured at its own pixels")
        check(whole?.source == "Studio Display" && whole?.title == "Whole screen", "and named for what it is")
        check(library.shots.count == 1 && library.selected == whole?.id, "it is first in the history and chosen")
        check(announced.count == 1 && source.grabs == 1, "one picture was taken for it")
        check(clipboardSize() == CGSize(width: 2880, height: 1800), "it is on the clipboard as it was taken")
        check(Clipboard.board.data(forType: .tiff) != nil, "as TIFF too, for the apps that want that")
        check(CardController.shared.isShowing, "and shown in the corner")
        CardController.shared.dismiss()
        library.flush()
        check(whole.map { FileManager.default.fileExists(atPath: library.folder.appendingPathComponent("\($0.id).png").path) } == true, "its picture is a file in the home's own folder")

        // An area: exactly the patch, so every pixel of the result is known.
        let patch = MadeUpScreen.patch
        let area = await choose(.area) { view in
            check(view.mode == .area && view.hintWords.hasPrefix("Drag over an area"), "choosing an area says what to do")
            view.pointerMoved(to: CGPoint(x: 300, y: 300))
            check(view.selection == nil, "moving the pointer chooses nothing")
            view.begin(at: patch.origin)
            view.drag(to: CGPoint(x: patch.maxX, y: patch.maxY))
            check(view.selection == patch, "a drag chooses the rectangle between its ends")
            view.release()
        }
        check(area?.mode == .area && area?.width == 28 && area?.height == 28, "an area is captured at the pixels it covers")
        if let area, let pixels = Pixels(library.picture(area.id)) {
            let all = [(0, 0), (27, 0), (0, 27), (27, 27), (14, 14)].allSatisfy { pixels[$0.0, $0.1].near(MadeUpScreen.patchColour) }
            check(all, "and holds exactly what was under the drag, corner to corner")
        } else {
            check(false, "the area's picture can be read")
        }
        check(!OverlayController.shared.isOpen && !Capturer.busy, "the choosing is gone afterwards")
        check(source.grabs == 2, "an area takes one picture of the screen, before the choosing")

        // A drag dragged backwards, and one that runs off the screen.
        let backwards = await choose(.area) { view in
            view.begin(at: CGPoint(x: 400, y: 300))
            view.drag(to: CGPoint(x: 200, y: 200))
            view.release()
        }
        check(backwards?.width == 400 && backwards?.height == 200, "a drag up and to the left chooses the same")
        let edge = await choose(.area) { view in
            view.begin(at: CGPoint(x: 1400, y: 880))
            view.drag(to: CGPoint(x: 2000, y: 1200))
            view.release()
        }
        check(edge?.width == 80 && edge?.height == 40, "a drag past the edge stops at the edge")

        // A slip of the hand, then giving up.
        let before = library.shots.count
        let nothing = await choose(.area) { view in
            view.begin(at: CGPoint(x: 100, y: 100))
            view.drag(to: CGPoint(x: 102, y: 101))
            view.release()
            check(OverlayController.shared.isOpen && view.selection == nil, "a drag of two points is a slip, and the choosing stays")
            if let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                view.keyDown(with: escape)
            } else {
                OverlayController.shared.cancel()
            }
        }
        check(nothing == nil && library.shots.count == before, "Escape gives the capture up and keeps nothing")

        // Space turns an area into a window and back.
        let window = await choose(.area) { view in
            if let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) {
                view.keyDown(with: space)
            }
            check(view.mode == .window && OverlayController.shared.mode == .window && view.hintWords.hasPrefix("Click a window"), "Space turns to choosing a window")
            view.pointerMoved(to: CGPoint(x: 20, y: 880))
            check(view.hovered == nil, "the desktop is no window")
            view.release()
            check(OverlayController.shared.isOpen, "a click on the desktop chooses nothing")
            view.pointerMoved(to: CGPoint(x: 1200, y: 300))
            check(view.hovered == MadeUpScreen.notes, "the window under the pointer is the one offered")
            view.pointerMoved(to: CGPoint(x: 400, y: 450))
            check(view.hovered == MadeUpScreen.browser, "where two overlap, the front one")
            view.pointerMoved(to: CGPoint(x: 1200, y: 300))
            view.release()
        }
        let shadow = (Int(Trim.shadowSide * 4), Int((Trim.shadowTop + Trim.shadowBottom) * 2))
        check(window?.mode == .window && window?.source == "Notes" && window?.title == "Notes", "a window is captured by itself and named for its app")
        check(window?.width == 1000 + shadow.0 && window?.height == 1160 + shadow.1, "with a soft shadow around it")
        check(source.grabs == 6 + 1, "a window is asked for by itself, not cut out of the screen")
        if let window, let pixels = Pixels(library.picture(window.id)) {
            check(pixels[2, 2].a == 0 && pixels[Int(Trim.shadowSide * 2) + 80, Int(Trim.shadowTop * 2) + 200].near(RGB(0xFFFDF4)), "clear at the corner, the window inside")
        }

        // The window shortcut, with the shadow switched off.
        Preferences.shared.windowShadow = false
        let bare = await choose(.window) { view in
            check(view.mode == .window, "the window shortcut starts with windows")
            view.pointerMoved(to: CGPoint(x: 200, y: 200))
            view.release()
        }
        check(bare?.source == "Charts" && bare?.width == 1280 && bare?.height == 860, "without its shadow a window is exactly its own size")
        Preferences.shared.windowShadow = true

        // Pressing the shortcut again while choosing gives up.
        let first = Task { @MainActor in await Capturer.run(.area) }
        await until { OverlayController.shared.isOpen }
        let second = await Capturer.run(.area)
        let firstResult = await first.value
        check(second == nil && firstResult == nil && !OverlayController.shared.isOpen, "the shortcut again while choosing gives the capture up")

        // After a capture: save it too, and neither.
        Preferences.shared.savesAfterCapture = true
        let saved = await Capturer.run(.screen)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Preferences.shared.saveFolder.path)) ?? []
        check(saved != nil && files.count == 1 && files[0].hasPrefix("Dotsnap ") && files[0].hasSuffix(".png"), "with saving on, a capture is written into the folder under a dated name")
        Preferences.shared.savesAfterCapture = false
        Preferences.shared.copiesAfterCapture = false
        Clipboard.board.clearContents()
        _ = await Capturer.run(.screen)
        check(Clipboard.board.data(forType: .png) == nil, "with copying off, the clipboard is left alone")
        Preferences.shared.copiesAfterCapture = true
        Preferences.shared.showsCard = false
        CardController.shared.dismiss()
        _ = await Capturer.run(.screen)
        check(!CardController.shared.isShowing, "with the corner off, nothing shows up there")
        Preferences.shared.showsCard = true
        Capturer.taken = wired
        check(Capturer.lastError == nil, "none of this went wrong")

        // What is no longer there.
        var gone = false
        do { _ = try await source.grab(WindowInfo(id: 99, app: "Gone", title: "", frame: .zero)) } catch { if case CaptureError.windowGone = error { gone = true } }
        check(gone, "a window that has closed is said to be gone")
        var none = false
        do { _ = try await source.grab(ScreenInfo(id: 7, name: "Gone", frame: .zero, scale: 1)) } catch { if case CaptureError.noScreen = error { none = true } }
        check(none, "and a screen that was unplugged")
        CardController.shared.dismiss()
    }

    /// The first button a new user sees has no menu to wait for, and its window is not in the picture.
    private static func captureButton() async {
        guard let source else { return }
        let grabs = source.grabs
        EmptyPane().start.action?()
        // Turns, not time: however busy the Mac is, a capture that waits for nothing is under way after a few.
        for _ in 0..<20 where !Capturer.busy { await Task.yield() }
        check(Capturer.busy, "the button in the empty window captures at once")
        await until { OverlayController.shared.isOpen }
        check(source.grabs == grabs + 1 && OverlayController.shared.isOpen, "and an area can be chosen")
        OverlayController.shared.cancel()
        await until { !Capturer.busy }
        let window = NSWindow(contentRect: CGRect(x: -40_000, y: -40_000, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        check(window.screenNumber.map { LiveScreen.hidden().contains($0) } == true, "the window it is in is left out of the picture, as every window of the app's own is")
        window.orderOut(nil)
    }

    /// A screen whose pictures say when their memory is given back. Two displays side by side.
    private final class CountedScreen: ScreenSource {
        nonisolated(unsafe) static var held = 0
        private(set) var made = 0

        func screens() -> [ScreenInfo] {
            (0..<2).map { ScreenInfo(id: UInt32($0 + 1), name: "Display \($0 + 1)", frame: CGRect(x: $0 * 400, y: 0, width: 400, height: 300), scale: 2) }
        }
        func windows() -> [WindowInfo] { [WindowInfo(id: 5, app: "Test", title: "", frame: CGRect(x: 40, y: 40, width: 100, height: 80))] }
        func pointer() -> CGPoint { .zero }
        func grab(_ screen: ScreenInfo) async throws -> CGImage { made += 1; return Self.picture(800, 600) }
        func grab(_ window: WindowInfo) async throws -> CGImage { CoreSelfTest.plain(200, 160) }

        static func picture(_ width: Int, _ height: Int) -> CGImage {
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: width * height * 4, alignment: 16)
            for i in 0..<width * height * 4 { bytes.storeBytes(of: i % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: i / 4 &* 31), toByteOffset: i, as: UInt8.self) }
            held += 1
            let provider = CGDataProvider(dataInfo: nil, data: bytes, size: width * height * 4) { _, data, _ in
                UnsafeMutableRawPointer(mutating: data).deallocate()
                DispatchQueue.main.async { CountedScreen.held -= 1 }
            }!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        }
    }

    /// When the choosing ends nothing holds a whole screen any more, whatever was chosen, while the capture
    /// is held by the history, the clipboard, the corner and a pin.
    private static func screenLetGo() async {
        let usual = Screens.source, shots = Library.shared.shots.count
        let counted = CountedScreen()
        Screens.source = counted
        defer { Screens.source = usual }
        weak var overlay: OverlayView?
        var held = 0
        let area = await choose(.area) { view in
            overlay = view
            held = CountedScreen.held
            view.pointerMoved(to: CGPoint(x: 60, y: 60))
            view.begin(at: CGPoint(x: 60, y: 60))
            view.drag(to: CGPoint(x: 160, y: 120))
            CATransaction.flush()
            view.release()
        }
        check(held == 2 && counted.made == 2, "both screens are held still while an area is chosen")
        if let area { PinController.shared.pin(area.id) }
        await until { CountedScreen.held == 0 && overlay == nil }
        check(area != nil && area.map { Library.shared.picture($0.id)?.width == 200 } == true && PinController.shared.pins.count == 1, "the area is in the history and pinned")
        check(overlay == nil && CountedScreen.held == 0, "and neither whole screen is held any more")
        PinController.shared.closeAll()

        // Several in a row, each held by the history.
        var several: [Shot] = []
        for step in 0..<4 {
            let shot = await choose(.area) { view in
                view.begin(at: CGPoint(x: 10 * step, y: 10))
                view.drag(to: CGPoint(x: 10 * step + 50, y: 60))
                view.release()
            }
            if let shot { several.append(shot) }
        }
        await until { CountedScreen.held == 0 }
        check(several.count == 4 && CountedScreen.held == 0, "nor after four areas in a row")

        // Given up, and turned into a window.
        _ = await choose(.area) { $0.onPick(nil) }
        await until { CountedScreen.held == 0 }
        check(CountedScreen.held == 0, "nor after giving up")
        let window = await choose(.window) { view in
            view.pointerMoved(to: CGPoint(x: 60, y: 60))
            view.release()
        }
        await until { CountedScreen.held == 0 }
        check(window != nil && CountedScreen.held == 0, "nor after a window")

        // The rest of the checks find the history as it was.
        CardController.shared.dismiss()
        for shot in Library.shared.shots.prefix(Library.shared.shots.count - shots) { Library.shared.remove(shot.id) }
        Library.shared.selected = Library.shared.shots.first?.id
    }

    private static func history() async {
        let library = Library.shared
        let before = library.shots
        check(before.count >= 8 && before.first?.mode == .screen, "the history has every capture, the newest first")
        // Marks are kept with a capture and read back.
        if var shot = before.last {
            shot.marks = [Mark(kind: .box, a: CGPoint(x: 10, y: 10), b: CGPoint(x: 90, y: 60), ink: .blue, weight: 3)]
            shot.crop = CGRect(x: 0, y: 0, width: 100, height: 100)
            library.update(shot)
        }
        library.flush()
        let wanted = library.shots
        library.load()
        check(library.shots == wanted && library.shots.last?.marks.first?.ink == .blue && library.shots.last?.crop != nil, "captures, their marks and their cropping are read back as they were kept")
        check(library.thumb(wanted[0].id).map { max($0.width, $0.height) == 320 } == true, "a small copy for the list is 320 pixels at most")
        check(Sidebar.facts(for: wanted[0]).hasPrefix("Today "), "a capture from today says so")
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
        check(ShotWords.when(noon.addingTimeInterval(-86_400), now: noon).hasPrefix("Yesterday 12:00"), "one from the day before says yesterday")
        check(!ShotWords.when(noon.addingTimeInterval(-86_400 * 9), now: noon).contains("day"), "an older one gives its date")

        // Taking one out chooses its neighbour; the files go with it.
        let second = wanted[1].id
        library.selected = second
        library.remove(second)
        library.flush()
        check(library.shot(second) == nil && library.selected == wanted[2].id, "a deleted capture is gone and the next one is chosen")
        check(!FileManager.default.fileExists(atPath: library.folder.appendingPathComponent("\(second).png").path), "and so is its file")

        // The limit.
        Preferences.shared.historyLimit = 20
        let small = plain(40, 30)
        for index in 0..<24 { library.add(small, mode: .area, source: "Test", scale: 2, date: Date().addingTimeInterval(Double(index))) }
        library.flush()
        check(library.shots.count == 20, "the history keeps as many captures as it is told to")
        let pictures = ((try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []).filter { $0.hasSuffix(".png") && !$0.hasSuffix(".small.png") }
        check(pictures.count == 20, "and no files of the ones it let go")
        let room = await withCheckedContinuation { known in library.measure { known.resume(returning: $0) } }
        check(room > 0 && room == folderBytes(), "it knows how much room they take")
        Preferences.shared.historyLimit = 50

        library.clear()
        library.flush()
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []).filter { $0.hasSuffix(".png") }
        check(library.shots.isEmpty && library.selected == nil && left.isEmpty, "clearing the history leaves nothing behind")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Preferences.shared.saveFolder.path)) ?? []
        check(files.count == 1, "but a file that was saved stays where it is")
    }

    // MARK: Drawing

    private static func marks() {
        let white = plain(400, 300)
        var shot = Shot(mode: .area, width: 400, height: 300, scale: 2)
        func drawn(_ marks: [Mark], on picture: CGImage? = nil, crop: CGRect? = nil) -> Pixels? {
            shot.marks = marks
            shot.crop = crop
            return Pixels(Render.image(shot, picture: picture ?? white))
        }
        let red = Ink.red.rgb

        if let pixels = drawn([]) {
            check(pixels.width == 400 && pixels.height == 300 && pixels[200, 150].near(.white, by: 0), "a capture with nothing drawn on it is the capture")
        }
        if let pixels = drawn([Mark(kind: .line, a: CGPoint(x: 40, y: 150), b: CGPoint(x: 360, y: 150), ink: .red, weight: 2)]) {
            check(pixels[200, 150].near(red) && pixels[200, 153].near(red) && pixels[200, 100].near(.white, by: 2), "a line is its colour along its length, five points wide")
            check(!pixels[200, 164].near(red), "and no wider")
        }
        if let pixels = drawn([Mark(kind: .arrow, a: CGPoint(x: 40, y: 150), b: CGPoint(x: 360, y: 150), ink: .blue, weight: 2)]) {
            let blue = Ink.blue.rgb
            check(pixels[340, 150].near(blue) && pixels[330, 164].near(blue), "an arrow has a head wider than its shaft")
            check(pixels[100, 150].near(blue) && !pixels[100, 164].near(blue) && !pixels[372, 150].near(blue), "its shaft is one even colour, and it ends where the drag ended")
        }
        if let pixels = drawn([Mark(kind: .box, a: CGPoint(x: 300, y: 200), b: CGPoint(x: 100, y: 80), ink: .green, weight: 1)]) {
            let green = Ink.green.rgb
            check(pixels[100, 140].near(green) && pixels[300, 140].near(green) && pixels[200, 80].near(green) && pixels[200, 200].near(green), "a box is drawn on all four sides, whichever way it was dragged")
            check(pixels[200, 140].near(.white, by: 2), "and is empty inside")
        }
        // Marker pen: it colours a light page and leaves what is written on it readable.
        let page = Dots.bitmap(size: CGSize(width: 400, height: 300), scale: 1) { context in
            context.setFillColor(RGB.white.cg())
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            context.setFillColor(RGB.black.cg())
            context.fill(CGRect(x: 0, y: 140, width: 400, height: 20))
        }!
        if let pixels = drawn([Mark(kind: .highlight, a: CGPoint(x: 50, y: 100), b: CGPoint(x: 350, y: 200), ink: .yellow)], on: page) {
            let paper = pixels[200, 120], ink = pixels[200, 150]
            check(paper.r > 230 && paper.g > 200 && paper.b < 150, "marker pen turns a white page yellow")
            check(ink.r < 90 && ink.g < 90 && ink.b < 60, "and leaves black writing dark")
            check(pixels[20, 120].near(.white, by: 0), "outside it nothing changes")
        }
        if let pixels = drawn([Mark(kind: .highlight, a: CGPoint(x: 50, y: 100), b: CGPoint(x: 350, y: 200), ink: .yellow)], on: plain(400, 300, RGB(0x1C1C1F))) {
            let dark = pixels[200, 150]
            check(dark.r > 50 && dark.g > 45 && dark.b < 40, "on a dark page marker pen still shows")
        }
        // Hidden parts.
        let stripes = plain(400, 300, .white, stripes: true)
        var hide = Mark(kind: .hide, a: CGPoint(x: 96, y: 72), b: CGPoint(x: 288, y: 216), weight: 2)
        if let pixels = drawn([hide], on: stripes) {
            let inside = [pixels[150, 120], pixels[151, 120], pixels[152, 120], pixels[153, 120]]
            check(inside.allSatisfy { $0.r > 70 && $0.r < 185 }, "a hidden part is blocks of grey where the stripes were")
            check(pixels[20, 120].r == 0 && pixels[22, 120].r == 255, "what is outside it stays sharp")
            check(pixels[150, 120] == pixels[156, 120], "each block is one colour")
        }
        hide.style = .blur
        if let pixels = drawn([hide], on: stripes) {
            check(pixels[180, 140].r > 70 && pixels[180, 140].r < 185 && pixels[181, 140].r > 70 && pixels[181, 140].r < 185, "blurring smears the stripes into grey")
        }
        let secret = Dots.bitmap(size: CGSize(width: 400, height: 300), scale: 1) { context in
            context.setFillColor(RGB.white.cg())
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            ("4242 4242" as NSString).draw(at: CGPoint(x: 110, y: 120), withAttributes: [.font: NSFont.systemFont(ofSize: 36, weight: .bold), .foregroundColor: NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
        }!
        hide.style = .pixelate
        hide.weight = 1
        if let before = Pixels(secret), let pixels = drawn([hide], on: secret) {
            var darkBefore = 0, darkAfter = 0
            for y in 100..<180 { for x in 100..<288 {
                if before[x, y].r < 60 { darkBefore += 1 }
                if pixels[x, y].r < 60 { darkAfter += 1 }
            } }
            check(darkBefore > 500 && darkAfter == 0, "no stroke of hidden writing is left at its own darkness, even with the finest blocks")
        }
        // Steps and words.
        if let pixels = drawn([Mark(kind: .step, a: CGPoint(x: 200, y: 150), b: CGPoint(x: 200, y: 150), ink: .violet, weight: 2, number: 1)]) {
            let violet = Ink.violet.rgb
            check(pixels[200 - 14, 150].near(violet) && pixels[200, 150 - 16].near(violet), "a step is a disc of its colour")
            check(pixels[200, 150].near(.white, by: 12), "with its number written on it")
            check(pixels[200 + 40, 150].near(.white, by: 2), "28 points across at the middle size")
        }
        let words = Mark(kind: .text, a: CGPoint(x: 60, y: 100), b: CGPoint(x: 60, y: 100), ink: .red, weight: 2, text: "Here\nand here")
        let bounds = Render.bounds(words, scale: 2)
        check(bounds.minX == 60 && bounds.minY == 100 && bounds.width > 150 && bounds.height > 80, "words take the room their lines need")
        if let pixels = drawn([words]) {
            var inked = 0
            for y in Int(bounds.minY)..<Int(bounds.maxY) { for x in Int(bounds.minX)..<min(Int(bounds.maxX), 400) where pixels[x, y].near(red, by: 10) { inked += 1 } }
            check(inked > 800, "and are written in their colour, inside that room")
        }
        check(Render.hit(words, at: CGPoint(x: 80, y: 120), scale: 2, slack: 4) && !Render.hit(words, at: CGPoint(x: 80, y: 260), scale: 2, slack: 4), "a click on words finds them")
        // Order: what is drawn lies over what is hidden, whichever came first.
        let over = Mark(kind: .line, a: CGPoint(x: 96, y: 144), b: CGPoint(x: 288, y: 144), ink: .red, weight: 2)
        hide.weight = 2
        if let pixels = drawn([over, hide], on: stripes) {
            check(pixels[190, 144].near(red), "a line drawn before a part was hidden still lies over it")
        }
        // Cropping.
        if let pixels = drawn([over], crop: CGRect(x: 96, y: 72, width: 192, height: 144)) {
            check(pixels.width == 192 && pixels.height == 144 && pixels[96, 72].near(red), "a cropped capture is the kept part, with its marks where they were")
        }
        // Where the pointer finds a mark.
        let line = Mark(kind: .line, a: CGPoint(x: 0, y: 0), b: CGPoint(x: 100, y: 0), ink: .red, weight: 1)
        check(Render.hit(line, at: CGPoint(x: 50, y: 5), scale: 2, slack: 6) && !Render.hit(line, at: CGPoint(x: 50, y: 20), scale: 2, slack: 6) && !Render.hit(line, at: CGPoint(x: 120, y: 0), scale: 2, slack: 6), "a line is found along its length and not beyond its ends")
        let box = Mark(kind: .box, a: CGPoint(x: 0, y: 0), b: CGPoint(x: 200, y: 200), ink: .red, weight: 1)
        check(Render.hit(box, at: CGPoint(x: 2, y: 100), scale: 2, slack: 6) && !Render.hit(box, at: CGPoint(x: 100, y: 100), scale: 2, slack: 6), "a box is found on its edge, so what is inside it can still be clicked")
        check(Render.handles(box).count == 4 && Render.handles(line).count == 2 && Render.handles(words).isEmpty, "a box has four corners to pull, a line two ends, words none")
        check(Render.distance(CGPoint(x: 5, y: 5), CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)) == 5, "distance to a stretch of line")
    }

    /// An arrow is worked out in the rectangle it stays inside. Drawn with all the room there is it has to come
    /// out the same to the last byte, whatever its length and way and however the drawing is scaled.
    private static func arrows() {
        let width = 420, height = 320
        func drawn(_ zoom: CGFloat, _ move: CGPoint, clear: Bool, _ body: (CGContext) -> Void) -> [UInt8]? {
            Dots.bitmap(size: CGSize(width: width, height: height), scale: 1) { context in
                context.setFillColor(RGB(0x7FA0C0).cg(clear ? 0.5 : 1))
                context.fill(CGRect(x: 0, y: 0, width: clear ? width / 2 : width, height: height))
                context.scaleBy(x: zoom, y: zoom)
                context.translateBy(x: move.x, y: move.y)
                body(context)
            }?.dataProvider?.data.map { [UInt8]($0 as Data) }
        }
        // As `Render` draws it, but for the rectangle.
        func roomy(_ mark: Mark, scale: CGFloat, zoom: CGFloat, in context: CGContext) {
            let thick = Render.pick(Render.widths, mark.weight) * scale
            context.setShadow(offset: CGSize(width: 0, height: -1.2 * scale * zoom), blur: 3.5 * scale * zoom, color: RGB.black.cg(0.38))
            context.setFillColor(mark.ink.rgb.cg())
            context.setStrokeColor(mark.ink.rgb.cg())
            context.setLineWidth(thick * 0.3)
            context.setLineJoin(.round)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.addPath(Render.arrow(from: mark.a, to: mark.b, width: thick))
            context.drawPath(using: .fillStroke)
            context.endTransparencyLayer()
        }
        var differ = 0, unseen = 0, count = 0, out: CGFloat = 0
        // Straight ones fill their rectangle to its edge, so half of them are.
        let turns: [CGFloat] = [0, 90, 180, 270, 17, 45, 131, 248]
        for (index, zoom) in [1, 0.31, 0.73, 1.37, 5.2].enumerated() {
            for scale in [1.0, 2, 3] {
                for weight in 1...3 {
                    for (turn, degrees) in turns.enumerated() {
                        for (at, length) in [0, 0.4, 9, 60, 170, 4000].enumerated() {
                            // In the middle, at the left edge, and starting outside the picture.
                            let start = [CGPoint(x: 210, y: 160), CGPoint(x: 0, y: 160.4), CGPoint(x: 431, y: 97)][(count / 5) % 3]
                            let a = CGPoint(x: start.x / zoom, y: start.y / zoom)
                            let mark = Mark(kind: .arrow, a: a, b: CGPoint(x: a.x + cos(degrees * .pi / 180) * length / zoom, y: a.y + sin(degrees * .pi / 180) * length / zoom), ink: Ink.allCases[(at + turn) % 8], weight: weight)
                            let move = CGPoint(x: CGFloat(index) * 0.27, y: CGFloat(index) * -0.41)
                            var shot = Shot(mode: .area, width: width, height: height, scale: scale)
                            shot.marks = [mark]
                            let thick = Render.pick(Render.widths, weight) * scale
                            let outline = Render.arrow(from: mark.a, to: mark.b, width: thick).copy(strokingWithWidth: thick * 0.3, lineCap: .butt, lineJoin: .round, miterLimit: 10).boundingBoxOfPath
                            let room = Render.bounds(mark, scale: scale)
                            out = max(out, room.minX - outline.minX, room.minY - outline.minY, outline.maxX - room.maxX, outline.maxY - room.maxY)
                            let veil = Veil(plain(2, 2))
                            let clear = count % 2 == 1
                            let now = drawn(zoom, move, clear: clear) { Render.marks(shot, veil: veil, in: $0) }
                            if now == nil || now != drawn(zoom, move, clear: clear, { roomy(mark, scale: scale, zoom: zoom, in: $0) }) { differ += 1 }
                            if now == drawn(zoom, move, clear: clear, { _ in }) { unseen += 1 }
                            count += 1
                        }
                    }
                }
            }
        }
        check(differ == 0, "\(count) arrows of every length, way and size are the same to the last byte as with all the room there is (\(differ) are not)")
        check(out < 0.05, "none reaches out of the rectangle it is said to stay inside")
        check(unseen < count / 3, "and most of them are in the picture to be compared")
    }

    private static func files() {
        let folder = App.home.appendingPathComponent("Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clear = Trim.shadowed(plain(100, 60, RGB(0x30D158)), scale: 2) ?? plain(100, 60)
        let png = folder.appendingPathComponent("a.png"), jpeg = folder.appendingPathComponent("a.jpg")
        try? PictureFile.data(clear, format: .png, scale: 2)?.write(to: png)
        try? PictureFile.data(clear, format: .jpeg, scale: 2)?.write(to: jpeg)
        let backPNG = PictureFile.read(png), backJPEG = PictureFile.read(jpeg)
        check(backPNG?.width == clear.width && backPNG?.height == clear.height && backPNG?.pixel(0, 0)?.a == 0, "a PNG keeps every pixel and what is clear")
        check(PictureFile.dpi(png) == 144 && PictureFile.dpi(jpeg) == 144, "a file from a Retina screen says 144 dots an inch, so it opens at the size it had")
        check(backJPEG?.width == clear.width && backJPEG?.pixel(0, 0)?.near(.white, by: 4) == true, "a JPEG has white where the picture was clear")
        let one = PictureFile.data(plain(50, 50), format: .png, scale: 1)
        try? one?.write(to: folder.appendingPathComponent("b.png"))
        check(PictureFile.dpi(folder.appendingPathComponent("b.png")) == 72, "and one from a plain screen says 72")

        let date = DateComponents(calendar: Calendar.current, year: 2026, month: 12, day: 6, hour: 14, minute: 3, second: 22).date ?? Date()
        check(ShotWords.fileName(date) == "Dotsnap 2026-12-06 at 14.03.22", "a saved file is named for the app and the moment")
        let free = Exporter.freeName("a", ext: "png", in: folder)
        check(free.lastPathComponent == "a 2.png", "a name that is taken gets a number")
        try? Data().write(to: free)
        check(Exporter.freeName("a", ext: "png", in: folder).lastPathComponent == "a 3.png", "and the next one the next number")

        // Saving, by hand.
        let library = Library.shared
        let shot = library.add(clear, mode: .window, source: "Charts", scale: 2, date: date)
        let target = App.home.appendingPathComponent("Elsewhere", isDirectory: true)
        guard case .success(let first) = Exporter.save(shot.id, to: target) else { check(false, "a capture can be saved"); return }
        check(first.lastPathComponent == "Dotsnap 2026-12-06 at 14.03.22.png" && PictureFile.read(first)?.width == clear.width, "a capture is saved whole, in a folder that is made if need be")
        guard case .success(let again) = Exporter.save(shot.id, format: .jpeg, to: target) else { check(false, "a capture can be saved as JPEG"); return }
        guard case .success(let third) = Exporter.save(shot.id, to: target) else { check(false, "a capture can be saved twice"); return }
        check(again.pathExtension == "jpg" && third.lastPathComponent.hasSuffix("at 14.03.22 2.png"), "saved again it never writes over the first")
        let blocked = folder.appendingPathComponent("b.png").appendingPathComponent("inside")
        if case .failure(.folder) = Exporter.save(shot.id, to: blocked) { check(true, "a folder that cannot be made is said so") } else { check(false, "a folder that cannot be made is said so") }
        if case .failure(.nothing) = Exporter.save("no-such-capture") { check(true, "a capture that is gone cannot be saved") } else { check(false, "a capture that is gone cannot be saved") }

        // Dragging out.
        let dragged = Exporter.dragFile(shot.id)
        check(dragged.map { $0.path.hasPrefix(Exporter.dragFolder.path) && FileManager.default.fileExists(atPath: $0.path) } == true, "a capture that is dragged out is a file in the app's own folder")
        let item = DragSource.shared.item(for: shot.id, frame: CGRect(x: 0, y: 0, width: 60, height: 40))
        check(item != nil, "and the drag carries that file")
        Exporter.emptyDragFolder()
        check(!FileManager.default.fileExists(atPath: Exporter.dragFolder.path), "the files made for dragging are cleared away at the next launch")
        check(Exporter.folderWords(URL(fileURLWithPath: "/tmp/Screenshots")) == "Screenshots", "a folder is named by its last part")
        check(Clipboard.copy(shot.id) && clipboardSize() == CGSize(width: clear.width, height: clear.height), "a capture is copied with what is drawn on it")
        library.remove(shot.id)
    }

    /// PNG packed on several cores has to be, read back, what ImageIO's own file is.
    private static func packer() {
        func theirs(_ image: CGImage, _ scale: Double = 2) -> Data? {
            PictureFile.written(image, "public.png", [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale])
        }
        func ours(_ image: CGImage, _ scale: Double = 2, threads: Int = Packer.most) -> Data? {
            Packer.png(image, threads: threads, least: 0) { theirs($0, scale) }
        }
        /// Everything ImageIO reads out of a file: the pixels as they lie in memory, how they lie, and what is said about them.
        func same(_ a: Data?, _ b: Data?) -> Bool {
            guard let a, let b, let one = CGImageSourceCreateWithData(a as CFData, nil), let two = CGImageSourceCreateWithData(b as CFData, nil),
                  let first = CGImageSourceCreateImageAtIndex(one, 0, nil), let second = CGImageSourceCreateImageAtIndex(two, 0, nil),
                  let said = CGImageSourceCopyPropertiesAtIndex(one, 0, nil) as NSDictionary?, let meant = CGImageSourceCopyPropertiesAtIndex(two, 0, nil) as NSDictionary? else { return false }
            return first.width == second.width && first.height == second.height && first.bitmapInfo == second.bitmapInfo
                && first.bitsPerComponent == second.bitsPerComponent && first.bitsPerPixel == second.bitsPerPixel && first.bytesPerRow == second.bytesPerRow
                && first.colorSpace?.copyICCData() == second.colorSpace?.copyICCData() && said == meant
                && first.dataProvider?.data as Data? == second.dataProvider?.data as Data?
        }
        /// A strict look at the parts of a file: each check sum, their order, and one whole stream of pixels.
        func parts(_ data: Data?) -> (names: [String], notes: [Data], pixels: [UInt8])? {
            guard let data else { return nil }
            let bytes = [UInt8](data)
            var at = 8, names: [String] = [], notes: [Data] = [], stream: [UInt8] = []
            func number(_ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
            while at + 12 <= bytes.count, at + 12 + number(at) <= bytes.count {
                let length = number(at), named = Array(bytes[(at + 4)..<(at + 8 + length)])
                guard Int(crc32_z(0, named, named.count)) == number(at + 8 + length) else { return nil }
                let name = String(decoding: named[..<4], as: UTF8.self)
                if name == "IDAT" { stream += named[4...] } else { notes.append(Data(named)) }
                if name != "IDAT" || names.last != "IDAT" { names.append(name) }
                at += 12 + length
            }
            guard at == bytes.count, notes.count > 1, notes[0].count == 17 else { return nil }
            let size = notes[0].dropFirst(4).prefix(8).map { Int($0) }
            let width = size[..<4].reduce(0) { $0 << 8 | $1 }, height = size[4...].reduce(0) { $0 << 8 | $1 }
            let room = (width * (notes[0][13] == 2 ? 3 : 4) + 1) * height
            var pixels = [UInt8](repeating: 0, count: room + 1), made = uLong(room + 1), read = uLong(stream.count)
            // This also holds the stream to its own check sum.
            guard uncompress2(&pixels, &made, stream, &read) == Z_OK, Int(made) == room, Int(read) == stream.count else { return nil }
            return (names, notes, pixels)
        }

        let little = CGBitmapInfo.byteOrder32Little.rawValue
        let layouts: [(String, UInt32)] = [
            ("RGBA", CGImageAlphaInfo.premultipliedLast.rawValue), ("BGRA", CGImageAlphaInfo.premultipliedFirst.rawValue | little),
            ("RGBX", CGImageAlphaInfo.noneSkipLast.rawValue), ("BGRX", CGImageAlphaInfo.noneSkipFirst.rawValue | little),
        ]
        let screen = CGColorSpace(name: CGColorSpace.sRGB)!, wide = CGColorSpace(name: CGColorSpace.displayP3)!
        /// A picture of made-up bytes, each asked for by row and place in it, with `spare` bytes after every row.
        func made(_ width: Int, _ height: Int, _ info: UInt32, spare: Int = 0, space: CGColorSpace = screen, bits: Int = 8, _ byte: (Int, Int) -> UInt8) -> CGImage? {
            let row = width * bits / 2 + spare
            var bytes = [UInt8](repeating: 0, count: row * height)
            for y in 0..<height { for x in 0..<row { bytes[y * row + x] = byte(y, x) } }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: row, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }

        // Every colour under every alpha: a row for each alpha, the colours along it, also the ones too strong for it.
        for (name, info) in layouts {
            let pairs = made(256, 256, info) { y, x in x % 4 == 3 ? UInt8(y) : UInt8(x / 4) }
            check(pairs.map { same(ours($0), theirs($0)) } == true, "\(name): every colour under every alpha is packed as ImageIO packs it")
        }
        // Sizes that are odd, thin, tall or one pixel, whole and cut from a larger picture, on a few threads and on several.
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func chance() -> UInt64 { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed >> 8 }
        var differ: [String] = [], tried = 0
        for (width, height) in [(1, 1), (1, 900), (2300, 1), (3, 5000), (331, 257), (640, 401)] {
            for (name, info) in layouts {
                for space in [screen, wide] {
                    let kind = tried % 3, soft = tried % 2 == 0
                    let whole = made(width, height, info, spare: tried % 5 * 4, space: space) { y, x in
                        if x % 4 == 3, !soft || y % 7 < 4 { return 255 }
                        return kind == 0 ? UInt8(truncatingIfNeeded: chance()) : kind == 1 ? UInt8(truncatingIfNeeded: x / 9 + y) : (x / 40 + y / 11) % 2 == 0 ? 240 : 30
                    }
                    let cut = whole?.cropping(to: CGRect(x: width / 3, y: height / 4, width: max(width / 2, 1), height: max(height / 2, 1)))
                    for picture in [whole, cut] {
                        tried += 1
                        guard let picture, let mine = ours(picture, 2), let other = theirs(picture, 2), same(mine, other), let a = parts(mine), let b = parts(other),
                              a.names == b.names, a.notes == b.notes, ours(picture, 2, threads: 2) == mine, ours(picture, 2, threads: 3) == mine else {
                            differ.append("\(name) \(width)x\(height)")
                            continue
                        }
                    }
                }
            }
        }
        check(differ.isEmpty, "\(tried) made-up pictures are valid files that read back as ImageIO's do and say what they say, the same on any number of threads \(differ.joined(separator: ", "))")
        // What lies between two rows, and colours where nothing shows, are never in the file.
        func hiding(_ secret: UInt8) -> CGImage? {
            made(301, 200, layouts[0].1, spare: 60) { y, x in x >= 301 * 4 ? secret : y < 50 ? (x % 4 == 3 ? 0 : secret) : 255 }
        }
        check(hiding(0).flatMap { ours($0) } != nil && hiding(0).flatMap { ours($0) } == hiding(173).flatMap { ours($0) }, "what lies beside the rows or under clear pixels leaves no trace in a file")
        let secret = plain(700, 500, stripes: true)
        var shot = Shot(mode: .area, width: 700, height: 500, scale: 2)
        shot.marks = [Mark(kind: .hide, a: CGPoint(x: 100, y: 100), b: CGPoint(x: 500, y: 400), ink: .red, weight: 2)]
        let hidden = Render.image(shot, picture: secret)
        let seen = hidden?.bytes().flatMap { bytes in made(700, 500, layouts[0].1) { y, x in bytes[y * 2800 + x] } }
        check(hidden.flatMap { ours($0) } != nil && hidden.flatMap { ours($0) } == seen.flatMap { ours($0) }, "with a part hidden the file is made of what is seen and nothing else")
        // A finished file is looked over before it is used: no change to it may go unseen, not even one with the part's check sum made right again.
        let small = made(24, 20, layouts[0].1, space: wide) { y, x in x % 4 == 3 ? UInt8(255 - y * 9) : UInt8((x * 5 + y * 7) % 60) }
        let sample = small?.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)).flatMap { theirs($0) }
        if let small, let sample, let good = ours(small) {
            let bytes = [UInt8](good)
            var unseen = 0, at = 8
            while at + 12 <= bytes.count {
                let length = bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }, sum = at + 8 + length
                for place in at..<(sum + 4) {
                    var changed = bytes
                    changed[place] ^= 1 << (place % 8)
                    if Packer.holds(Data(changed), small, like: sample) { unseen += 1 }
                    guard place >= at + 4, place < sum else { continue }
                    let fresh = crc32_z(0, Array(changed[(at + 4)..<sum]), length + 4)
                    for byte in 0..<4 { changed[sum + byte] = UInt8(truncatingIfNeeded: fresh >> (24 - byte * 8)) }
                    // A few bits of a stream mean nothing. With those changed it is still the same picture.
                    if Packer.holds(Data(changed), small, like: sample), !same(Data(changed), good) { unseen += 1 }
                }
                at = sum + 4
            }
            let short = (0..<bytes.count).allSatisfy { !Packer.holds(good.prefix($0), small, like: sample) }
            check(Packer.holds(good, small, like: sample) && at == bytes.count && unseen == 0 && short, "a file with any byte changed or missing is not handed out")
            let other = made(24, 20, layouts[0].1, space: wide) { y, x in (x % 4 == 3 ? UInt8(255 - y * 9) : UInt8((x * 5 + y * 7) % 60)) + (y == 13 && x == 41 ? 1 : 0) }
            check(other.map { Packer.holds(good, $0, like: sample) } == false, "nor is a file that is one step of one colour off")
        } else { check(false, "a small picture is packed") }
        // What is not known here is left to ImageIO, and so is everything when ImageIO's own words are missing or strange.
        let deep = made(40, 30, CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue, bits: 16) { _, x in x % 8 > 5 ? 255 : UInt8(x % 200) }
        let grey = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage()
        let turned = made(40, 30, CGImageAlphaInfo.premultipliedFirst.rawValue) { _, x in x % 4 == 0 ? 255 : UInt8(x) }
        check([deep, grey, turned].allSatisfy { picture in picture.map { ours($0) == nil && PictureFile.data($0, format: .png, scale: 2) == theirs($0) } == true }, "sixteen bits, grey and other orders of bytes are left to ImageIO")
        let half = CGContext(data: nil, width: 700, height: 500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        half?.setFillColor(gray: 1, alpha: 1)
        half?.fill(CGRect(x: 0, y: 0, width: 350, height: 500))
        let masked = half?.makeImage().flatMap { secret.masking($0) }
        check(masked.map { ours($0) == nil && PictureFile.data($0, format: .png, scale: 2) == theirs($0) } == true, "a picture with a mask over it is left to ImageIO, which leaves out what the mask hides")
        let some = plain(700, 600, stripes: true)
        check(Packer.png(some) { _ in nil } == nil && Packer.png(some) { _ in Data([1, 2, 3]) } == nil && Packer.png(some) { theirs($0).map { $0.dropLast(20) } } == nil && Packer.png(some, least: 0) { _ in theirs(some) } == nil, "without ImageIO's words for the head of the file nothing is packed here")
        check(PictureFile.data(some, format: .png, scale: 2) == ours(some) && ours(some) != theirs(some), "a large picture does go through the packer")
        // Several at once, from threads that matter and threads that do not, while the main thread waits for them.
        let wanted = ours(some), results = OSAllocatedUnfairLock(initialState: 0)
        let group = DispatchGroup()
        for index in 0..<12 {
            DispatchQueue.global(qos: index % 2 == 0 ? .utility : .userInitiated).async(group: group) {
                if PictureFile.data(some, format: .png, scale: 2) == wanted { results.withLock { $0 += 1 } }
            }
        }
        let alongside = PictureFile.data(some, format: .png, scale: 2) == wanted
        check(group.wait(timeout: .now() + 20) == .success && results.withLock { $0 } == 12 && alongside, "thirteen pictures packed at the same time all come out right")
    }

    // MARK: The editor

    private static func editorModel() {
        let picture = plain(800, 600)
        let shot = Library.shared.add(picture, mode: .area, source: "Test", scale: 2)
        let editor = Editor(shot: shot, picture: picture, veil: Veil(picture))
        var changes = 0
        editor.changed = { changes += 1 }
        check(editor.tool == .select && !editor.canUndo && !editor.canRedo, "a capture opens on Select, with nothing to undo")
        var arrow = editor.newMark(.arrow, at: CGPoint(x: 10, y: 10))
        arrow.b = CGPoint(x: 200, y: 100)
        editor.add(arrow)
        editor.commit()
        check(editor.shot.marks.count == 1 && editor.canUndo && changes > 0, "a mark that is drawn can be undone")
        check(Library.shared.shot(shot.id)?.marks.count == 1, "and is kept with the capture at once")
        editor.selected = arrow.id
        editor.ink = .green
        check(editor.chosenMark?.ink == .green && Preferences.shared.ink == .green, "a new colour recolours the chosen mark, and the next mark starts with it")
        editor.weight = 3
        check(editor.chosenMark?.weight == 3, "and so does a new weight")
        editor.selected = nil
        editor.ink = .red
        check(editor.shot.marks[0].ink == .green, "with nothing chosen, a colour changes no mark")
        editor.selected = arrow.id
        check(editor.ink == .green && editor.weight == 3, "choosing a mark shows its colour and weight")
        check(editor.newMark(.step, at: .zero).number == 1, "the first step is 1")
        editor.add(editor.newMark(.step, at: CGPoint(x: 50, y: 50)))
        editor.add(editor.newMark(.step, at: CGPoint(x: 150, y: 50)))
        editor.commit()
        check(editor.shot.marks.filter { $0.kind == .step }.map(\.number) == [1, 2] && editor.shot.nextStep == 3, "steps count up")
        editor.undo()
        check(editor.shot.marks.count == 1 && editor.canRedo, "undo goes back one thing that was done")
        editor.redo()
        check(editor.shot.marks.count == 3 && !editor.canRedo, "redo brings it back")
        editor.undo()
        editor.add(editor.newMark(.box, at: .zero))
        editor.commit()
        check(!editor.canRedo, "something new after an undo ends the way forward")
        let hidden = Mark(kind: .hide, a: CGPoint(x: 0, y: 0), b: CGPoint(x: 400, y: 400))
        let pen = Mark(kind: .highlight, a: CGPoint(x: 0, y: 0), b: CGPoint(x: 400, y: 400), ink: .yellow)
        let dot = Mark(kind: .step, a: CGPoint(x: 300, y: 300), b: CGPoint(x: 300, y: 300), number: 9)
        editor.add(dot); editor.add(pen); editor.add(hidden)
        check(editor.mark(at: CGPoint(x: 300, y: 300), slack: 4)?.id == dot.id, "a click finds what is drawn before the marker pen under it")
        check(editor.mark(at: CGPoint(x: 350, y: 380), slack: 4)?.id == pen.id, "and marker pen before a hidden part")
        editor.remove(pen.id)
        check(editor.mark(at: CGPoint(x: 350, y: 380), slack: 4)?.id == hidden.id, "and a hidden part when nothing else is there")
        editor.selected = hidden.id
        editor.hideStyle = .blur
        check(editor.chosenMark?.style == .blur, "a hidden part can be turned from blocks to a blur")
        editor.tool = .crop
        check(editor.cropDraft == editor.shot.full, "cropping starts with the whole picture")
        editor.cropDraft = CGRect(x: 100, y: 50, width: 400, height: 300)
        editor.applyCrop()
        check(editor.shot.crop == CGRect(x: 100, y: 50, width: 400, height: 300) && editor.tool == .select, "a crop keeps the tried-out rectangle")
        check(editor.rendered().map { $0.width == 400 && $0.height == 300 } == true && editor.shot.sizeWords == "400 × 300", "the picture is then that size")
        check(Library.shared.picture(shot.id).map { $0.width == 800 } == true, "but the capture itself is never cut: the rest can come back")
        editor.tool = .crop
        editor.cropDraft = editor.shot.full
        editor.applyCrop()
        check(editor.shot.crop == nil, "choosing the whole picture again takes the crop off")
        editor.clearMarks()
        check(editor.shot.marks.isEmpty && editor.selected == nil, "all marks can be taken off at once")
        editor.undo()
        check(!editor.shot.marks.isEmpty, "and that can be undone too")
        Library.shared.remove(shot.id)
    }

    private static func canvas() {
        let library = Library.shared
        let shot = library.add(plain(800, 600), mode: .area, source: "Test", scale: 2)
        let main = MainWindow.shared
        main.edit(shot.id)
        main.root.layoutSubtreeIfNeeded()
        let pane = main.root.editor
        let canvas = pane.canvas
        guard let editor = pane.editor else { check(false, "the window opens a capture to draw on"); return }
        check(main.isOpen && main.window.frame.origin.x < -10_000, "in a scratch home the window is far off screen")
        check(!pane.isHidden && main.root.empty.isHidden && editor.shot.id == shot.id, "the chosen capture is the one being drawn on")
        check(canvas.zoom == 0.5 && canvas.sheetFrame.size == CGSize(width: 400, height: 300), "a capture is shown at the size it had on screen, never larger")
        let there = canvas.toView(CGPoint(x: 123, y: 456))
        check(near(canvas.toPicture(there), CGPoint(x: 123, y: 456), 0.01), "a place in the picture and in the view are the same place")
        func view(_ x: CGFloat, _ y: CGFloat) -> CGPoint { canvas.toView(CGPoint(x: x, y: y)) }
        func stroke(_ from: CGPoint, _ to: CGPoint, shift: Bool = false) {
            canvas.press(at: from)
            canvas.drag(to: to, shift: shift)
            canvas.release()
        }

        // A box, drawn, moved, reshaped, nudged, deleted and brought back.
        check(canvas.key("b", code: 11) && editor.tool == .box && pane.tools[.box]?.isOn == true, "B chooses the box, and the tool bar shows it")
        stroke(view(100, 100), view(300, 200))
        var box = editor.shot.marks.last
        check(editor.shot.marks.count == 1 && box?.kind == .box && near(box?.a ?? .zero, CGPoint(x: 100, y: 100)) && near(box?.b ?? .zero, CGPoint(x: 300, y: 200)), "a drag draws a box between its ends")
        check(editor.selected == box?.id && box?.ink == editor.ink, "the new mark is chosen and has the colour in use")
        stroke(view(100, 150), view(120, 160))
        box = editor.chosenMark
        check(editor.shot.marks.count == 1 && near(box?.a ?? .zero, CGPoint(x: 120, y: 110)) && near(box?.b ?? .zero, CGPoint(x: 320, y: 210)), "the mark just drawn can be dragged without changing tools")
        stroke(view(320, 210), view(400, 300))
        box = editor.chosenMark
        check(near(box?.a ?? .zero, CGPoint(x: 120, y: 110)) && near(box?.b ?? .zero, CGPoint(x: 400, y: 300)), "a corner can be pulled to reshape it")
        canvas.key("", code: 124)
        canvas.key("", code: 125, modifiers: [.shift])
        box = editor.chosenMark
        check(near(box?.a ?? .zero, CGPoint(x: 122, y: 130), 0.01), "the arrow keys move it a point, and ten with Shift")
        stroke(view(600, 500), view(601, 500))
        check(editor.shot.marks.count == 1, "a drag too short to mean anything leaves nothing")
        editor.selected = box?.id
        canvas.key("", code: 51)
        check(editor.shot.marks.isEmpty && editor.selected == nil, "Delete takes the chosen mark off")
        canvas.undo(nil)
        check(editor.shot.marks.count == 1 && pane.undo.layer?.opacity == 1, "Undo brings it back")
        canvas.redo(nil)
        check(editor.shot.marks.isEmpty, "Redo takes it off again")
        canvas.undo(nil)

        // Lines and arrows, with Shift.
        canvas.key("l", code: 37)
        stroke(view(100, 400), view(300, 430), shift: true)
        let line = editor.shot.marks.last
        check(line?.kind == .line && abs((line?.b.y ?? 0) - (line?.a.y ?? 1)) < 0.5 && (line?.b.x ?? 0) > 290, "Shift keeps a line straight")
        canvas.key("a", code: 0)
        stroke(view(500, 100), view(650, 240), shift: true)
        let arrow = editor.shot.marks.last
        check(arrow?.kind == .arrow && abs(abs((arrow?.b.x ?? 0) - 500) - abs((arrow?.b.y ?? 0) - 100)) < 0.5, "and turns an arrow to the nearest of eight directions")
        canvas.key("b", code: 11)
        stroke(view(500, 400), view(560, 520), shift: true)
        let square = editor.shot.marks.last
        check(square.map { abs($0.rect.width - $0.rect.height) < 0.5 } == true, "Shift makes a box square")

        // Steps.
        canvas.key("n", code: 45)
        for x in [600.0, 660.0, 720.0] {
            canvas.press(at: view(x, 60))
            canvas.release()
        }
        check(editor.shot.marks.filter { $0.kind == .step }.map(\.number) == [1, 2, 3], "three clicks with the step tool number 1, 2, 3")

        // Words.
        canvas.key("t", code: 17)
        canvas.press(at: view(60, 520))
        check(canvas.isTyping && pane.editor?.tool == .text, "a click with the text tool starts typing there")
        canvas.type("Look here")
        canvas.endTyping(keep: true)
        let words = editor.shot.marks.last
        check(!canvas.isTyping && words?.kind == .text && words?.text == "Look here" && editor.selected == words?.id, "Return makes the words a mark")
        let count = editor.shot.marks.count
        canvas.press(at: view(60, 300))
        canvas.type("gone")
        canvas.endTyping(keep: false)
        check(editor.shot.marks.count == count, "Escape while typing leaves nothing")
        canvas.press(at: view(60, 300))
        canvas.endTyping(keep: true)
        check(editor.shot.marks.count == count, "and so do no words at all")
        canvas.key("v", code: 9)
        if let words {
            let middle = Render.bounds(words, scale: 2)
            canvas.press(at: view(middle.midX, middle.midY), clicks: 2)
            check(canvas.isTyping, "a double click on words opens them again")
            canvas.type("Look there")
            canvas.endTyping(keep: true)
            check(editor.shot.marks.first { $0.id == words.id }?.text == "Look there" && editor.shot.marks.count == count, "and changes them in place")
            canvas.press(at: view(middle.midX, middle.midY), clicks: 2)
            canvas.type("")
            canvas.endTyping(keep: true)
            check(editor.shot.marks.count == count - 1, "words emptied out are taken off")
        }

        // Select: a click chooses, a click on nothing lets go, Escape too.
        canvas.press(at: view(121, 200)); canvas.release()
        check(editor.chosenMark?.kind == .box, "with the pointer tool a click on a mark chooses it")
        check(pane.swatches[editor.chosenMark?.ink ?? .black]?.isOn == true, "and the tool bar shows its colour")
        canvas.press(at: view(700, 560)); canvas.release()
        check(editor.selected == nil, "a click on nothing lets go")
        canvas.press(at: view(121, 200)); canvas.release()
        canvas.key("", code: 53)
        check(editor.selected == nil, "and so does Escape")

        // Hiding: the colours give way to blocks or blur.
        canvas.key("x", code: 7)
        check(pane.style.isHidden == false && pane.swatches[.red]?.isHidden == true, "the hide tool shows its two ways in the colours' place")
        stroke(view(200, 300), view(420, 380))
        check(editor.shot.marks.last?.kind == .hide && editor.shot.marks.last?.style == editor.hideStyle, "a drag hides a part")
        canvas.key("h", code: 4)
        check(pane.style.isHidden && pane.swatches[.red]?.isHidden == false, "the colours come back with any other tool")
        stroke(view(200, 420), view(420, 460))
        check(editor.shot.marks.last?.kind == .highlight, "a drag with the marker pen highlights")

        // Cropping by the corners.
        let marksBefore = editor.shot.marks
        canvas.key("c", code: 8)
        main.root.layoutSubtreeIfNeeded()
        check(editor.tool == .crop && !pane.apply.isHidden && !pane.reset.isHidden, "C starts cropping, with its two buttons")
        stroke(view(0, 0), view(200, 100))
        check(editor.cropDraft == CGRect(x: 200, y: 100, width: 600, height: 500), "a corner pulled in tries out a smaller picture")
        stroke(view(800, 600), view(700, 500))
        check(editor.cropDraft == CGRect(x: 200, y: 100, width: 500, height: 400), "and so does the opposite one")
        stroke(view(400, 300), view(300, 250))
        check(editor.cropDraft == CGRect(x: 100, y: 50, width: 500, height: 400), "the frame can be dragged as a whole")
        stroke(view(300, 250), view(-400, -400))
        check(editor.cropDraft == CGRect(x: 0, y: 0, width: 500, height: 400), "but not off the picture")
        pane.reset.action?()
        check(editor.cropDraft == editor.shot.full, "Whole Picture starts over")
        stroke(view(0, 0), view(200, 100))
        canvas.key("\r", code: 36)
        main.root.layoutSubtreeIfNeeded()
        check(editor.shot.crop == CGRect(x: 200, y: 100, width: 600, height: 500) && editor.tool == .select, "Return keeps the crop")
        check(editor.shot.marks == marksBefore, "cropping moves no mark")
        check(canvas.shown == CGRect(x: 200, y: 100, width: 600, height: 500) && canvas.sheetFrame.size == CGSize(width: 300, height: 250), "the picture is then shown cropped")
        check(pane.status.display.text == "600 × 500", "and the dots over it give the new size")
        check(EditorPane.facts(for: editor.shot).hasSuffix("cropped"), "the line under the name says it is cropped")
        check(pane.moreItems().map(\.title).contains("Show the Whole Picture Again"), "the whole picture is one choice away")

        // What is done with the picture.
        Clipboard.board.clearContents()
        pane.copyPicture()
        check(clipboardSize() == CGSize(width: 600, height: 500) && pane.status.display.text == "COPIED", "Copy puts the cropped, marked picture on the clipboard and says so in dots")
        pane.savePicture(nil)
        check(pane.lastSaved.flatMap { PictureFile.read($0) }.map { $0.width == 600 && $0.height == 500 } == true && pane.status.display.text == "SAVED", "Save writes the same picture")
        pane.savePicture(.jpeg)
        check(pane.lastSaved?.pathExtension == "jpg", "or a JPEG when asked")
        let dragsBefore = DragSource.shared.started
        if let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: main.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            pane.grip.onDrag?(event)
        }
        check(DragSource.shared.started == dragsBefore + 1, "the grip starts a drag of the picture as a file")
        let rendered = Pixels(editor.rendered())
        let copy = Pixels(library.rendered(shot.id))
        check(rendered != nil && rendered?.bytes == copy?.bytes, "what the editor shows and what is copied and saved are the same pixels")
        check(library.thumb(shot.id).map { $0.width == 320 && $0.height == 267 } == true, "the small picture in the list is the cropped one")

        // The list beside it.
        let sidebar = main.root.sidebar
        let other = library.add(plain(300, 200, RGB(0x30D158)), mode: .window, source: "Charts", scale: 2)
        main.root.layoutSubtreeIfNeeded()
        check(sidebar.rows.count == library.shots.count && sidebar.rows.first?.id == other.id && sidebar.rows.first?.selected == true, "a new capture is first in the list and chosen")
        check(pane.editor?.shot.id == other.id && pane.editor?.tool == .select, "and open, on Select again")
        sidebar.rows.last?.onClick?()
        check(library.selected == shot.id && pane.editor?.shot.id == shot.id && pane.editor?.shot.crop != nil, "a click on a row opens that capture as it was left")
        check(sidebar.menu(for: shot.id).items.map(\.title) == ["Copy", "Save", "Pin", "", "Delete"], "a row's menu copies, saves, pins and deletes")
        (sidebar.menu(for: other.id).items.last as? ActionItem)?.fire()
        check(library.shot(other.id) == nil && sidebar.rows.count == library.shots.count, "Delete takes the capture out of the list")

        // The smallest window still has room for everything.
        let frame = main.window.frame
        main.window.setFrame(CGRect(origin: frame.origin, size: MainWindow.smallest), display: true)
        main.root.layoutSubtreeIfNeeded()
        let lastWeight = pane.weights.last?.frame.maxX ?? 0
        check(lastWeight > 0 && lastWeight + 8 <= pane.undo.frame.minX, "at its smallest the tool bar's tools and its undo do not meet")
        pane.editor?.tool = .hide
        main.root.layoutSubtreeIfNeeded()
        check(pane.style.frame.maxX + 8 <= pane.undo.frame.minX, "nor with the hide tool chosen")
        check(pane.copy.frame.minX > 200 && (pane.status.isHidden || pane.status.frame.minX > 150), "and the buttons over the picture leave the name readable")
        pane.editor?.tool = .select
        main.window.setFrame(frame, display: true)
        main.root.layoutSubtreeIfNeeded()
    }

    // MARK: Looking closer

    /// Scrolling shows the picture larger and smaller, and what is larger than the view can be moved around.
    private static func closer() async {
        let library = Library.shared
        let main = MainWindow.shared
        let pane = main.root.editor
        let canvas = pane.canvas
        let shot = library.add(plain(800, 600, stripes: true), mode: .area, source: "Close", scale: 2)
        main.edit(shot.id)
        main.root.layoutSubtreeIfNeeded()
        guard let editor = pane.editor, editor.shot.id == shot.id else { check(false, "a capture is open to look closer at"); return }
        editor.tool = .select
        let bounds = canvas.bounds, margin = CanvasView.margin
        check(canvas.fit == 0.5 && canvas.zoom == 0.5 && !canvas.isZoomed && canvas.percent == 100 && pane.zoomed.isHidden, "left alone a capture is shown whole, at the size it had on screen")
        check(canvas.most == 4, "the closest look is eight times that size")

        // A wheel, a notch at a time, about the pointer.
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        canvas.scroll(by: 1, precise: false, at: centre)
        check(abs(canvas.zoom - 0.575) < 0.0001 && canvas.isZoomed && canvas.percent == 115, "a notch of the wheel shows it larger")
        main.root.layoutSubtreeIfNeeded()
        check(!pane.zoomed.isHidden && pane.zoomed.title == "115%" && pane.zoomed.frame.maxX <= pane.bounds.width - 20 && pane.zoomed.frame.minY > canvas.frame.maxY, "and the size is shown under the picture")
        check(canvas.sheetFrame.midX == bounds.midX.rounded() || abs(canvas.sheetFrame.midX - bounds.midX) <= 1, "what still fits stays in the middle")
        canvas.scroll(by: -1, precise: false, at: centre)
        main.root.layoutSubtreeIfNeeded()
        check(!canvas.isZoomed && canvas.zoom == 0.5 && pane.zoomed.isHidden, "a notch the other way shows it whole again, and never smaller than that")
        canvas.finishDrawing()
        canvas.scroll(by: -3, precise: false, at: centre)
        check(canvas.zoom == 0.5, "scrolling on that way changes nothing")
        check(!canvas.isHurried, "and draws nothing")

        // A trackpad says how far the fingers went.
        canvas.scroll(by: 50, precise: true, at: centre)
        check(abs(canvas.zoom - 0.5 * exp(0.5)) < 0.0001, "two fingers on a trackpad do the same, by how far they went")
        check(canvas.isHurried, "while the size changes the picture is drawn in a hurry")
        let settled = await until { !canvas.isHurried }
        check(settled, "and a moment later once more at its best")
        canvas.showAll()

        // The point under the pointer stays under it.
        let held = CGPoint(x: 620, y: 140)
        canvas.setZoom(3, around: canvas.toView(CGPoint(x: 400, y: 300)))
        let anchor = CGPoint(x: bounds.midX + 120, y: bounds.midY - 60)
        let under = canvas.toPicture(anchor)
        canvas.scroll(by: 1, precise: false, at: anchor)
        check(canvas.zoom > 3 && near(canvas.toPicture(anchor), under, 0.5), "the place under the pointer stays under it while the picture grows")
        canvas.scroll(by: 40, precise: false, at: anchor)
        check(canvas.zoom == 4 && canvas.percent == 800, "and it grows to eight times and no further")
        main.root.layoutSubtreeIfNeeded()
        check(pane.zoomed.title == "800%" && pane.hint.stringValue.hasPrefix("Drag the picture"), "the line under the picture says how to get around")
        _ = held

        // Only what is in view is drawn.
        let whole = canvas.sheetFrame
        check(whole.size == CGSize(width: 3200, height: 2400), "at eight times the picture is far larger than the view")
        let drawn = canvas.drawn
        check(drawn.frame == whole.intersection(bounds) && drawn.pixels.width <= bounds.width * canvas.dotScale + 1 && drawn.pixels.height <= bounds.height * canvas.dotScale + 1, "and only the part in view is drawn")

        // Moving around, as far as the edges.
        canvas.setZoom(4, around: nil)
        let before = canvas.sheetFrame
        canvas.pan(by: CGSize(width: -100, height: -50))
        check(canvas.sheetFrame.origin == CGPoint(x: before.minX - 100, y: before.minY - 50), "the picture moves by as much as it is pushed")
        canvas.pan(by: CGSize(width: 100_000, height: 100_000))
        check(canvas.sheetFrame.minX == margin && canvas.sheetFrame.minY == margin, "until its top left is in view, with a margin")
        canvas.pan(by: CGSize(width: -100_000, height: -100_000))
        check(canvas.sheetFrame.maxX == bounds.width - margin && canvas.sheetFrame.maxY == bounds.height - margin, "or its bottom right")
        canvas.pan(by: CGSize(width: 10, height: 10))
        check(canvas.sheetFrame.maxX == bounds.width - margin + 10, "and moving back starts at once")

        // The pointer: empty ground under the arrow tool for choosing moves the picture.
        let count = editor.shot.marks.count
        let start = canvas.sheetFrame
        canvas.press(at: CGPoint(x: 300, y: 200))
        check(canvas.isBusy, "a press on the picture with nothing under it takes hold of it")
        canvas.drag(to: CGPoint(x: 340, y: 230))
        canvas.drag(to: CGPoint(x: 380, y: 260))
        canvas.release()
        check(canvas.sheetFrame.origin == CGPoint(x: start.minX + 80, y: start.minY + 60) && editor.shot.marks.count == count && !canvas.isBusy, "and a drag moves it, drawing nothing")

        // Drawing lands where the pointer is, however close the look.
        editor.tool = .arrow
        let from = CGPoint(x: 250, y: 180), to = CGPoint(x: 420, y: 300)
        let a = canvas.toPicture(from), b = canvas.toPicture(to)
        canvas.press(at: from)
        canvas.drag(to: to)
        canvas.release()
        let arrow = editor.shot.marks.last
        check(editor.shot.marks.count == count + 1 && arrow.map { near($0.a, a, 0.01) && near($0.b, b, 0.01) } == true, "an arrow drawn close up lies where it was drawn")
        check(arrow.map { near(canvas.toView($0.b), to, 0.01) } == true, "and is shown there")
        main.root.layoutSubtreeIfNeeded()
        check(pane.hint.stringValue.hasPrefix("Hold Space"), "with a drawing tool the line names the Space key")

        // Space held is the hand, whatever the tool.
        editor.selected = nil
        let marks = editor.shot.marks.count
        let place = canvas.sheetFrame
        check(canvas.key(" ", code: 49), "Space is a key the picture knows")
        canvas.press(at: CGPoint(x: 500, y: 300))
        canvas.drag(to: CGPoint(x: 470, y: 280))
        canvas.release()
        check(canvas.sheetFrame.origin == CGPoint(x: place.minX - 30, y: place.minY - 20) && editor.shot.marks.count == marks, "with Space held a drag moves the picture and draws nothing")
        canvas.keyReleased(code: 49)
        canvas.press(at: CGPoint(x: 500, y: 300))
        canvas.drag(to: CGPoint(x: 560, y: 340))
        canvas.release()
        check(editor.shot.marks.count == marks + 1, "let go, the tool draws again")
        canvas.scroll(by: -1, precise: false, at: centre)
        check(canvas.zoom < 4, "scrolling works with a mark chosen")

        // Words typed close up are as large as they will be drawn.
        editor.tool = .text
        editor.selected = nil
        canvas.setZoom(2, around: nil)
        let spot = CGPoint(x: bounds.midX - 40, y: bounds.midY + 30)
        let where_ = canvas.toPicture(spot)
        canvas.press(at: spot)
        check(canvas.isTyping, "the text tool types close up too")
        canvas.type("Close")
        canvas.scroll(by: 2, precise: false, at: spot)
        check(canvas.isTyping && canvas.zoom > 2, "scrolling while typing keeps the words")
        canvas.endTyping(keep: true)
        let words = editor.shot.marks.last
        check(words?.kind == .text && words?.text == "Close" && abs((words?.a.x ?? 0) - where_.x) < 2, "and they are kept where they were typed")

        // Moved about, the picture is to the pixel what drawing it from nothing gives.
        editor.tool = .select
        editor.selected = nil
        func bytes(_ image: CGImage?) -> [UInt8] {
            guard let image, let data = image.dataProvider?.data else { return [] }
            return [UInt8](UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data)))
        }
        for size in [1.3, 0.8, 4.0] {
            canvas.setZoom(size, around: nil)
            canvas.finishDrawing()
            for (dx, dy) in [(-37.0, 12.0), (5.0, -64.0), (120.0, 90.0), (-3.0, -3.0), (0.0, 41.0), (-200.0, 0.0), (9000.0, 9000.0), (-60.0, -45.0)] {
                canvas.pan(by: CGSize(width: dx, height: dy))
            }
            let moved = bytes(canvas.drawnImage)
            canvas.forgetGround()
            canvas.redraw()
            let fresh = bytes(canvas.drawnImage)
            let apart = moved.count == fresh.count ? zip(moved, fresh).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } : 255
            check(!moved.isEmpty && apart == 0, "moved about at \(Int(size * 200))%, the picture is to the pixel what drawing it afresh gives")
        }

        // Keys and the menu.
        editor.tool = .select
        canvas.showAll()
        check(canvas.key("=", code: 24, modifiers: .command) && abs(canvas.zoom - 0.75) < 0.0001, "Command and plus shows it half as large again")
        check(canvas.key("+", code: 24, modifiers: [.command, .shift]) && abs(canvas.zoom - 1.125) < 0.0001, "with or without Shift")
        check(canvas.key("-", code: 27, modifiers: .command) && abs(canvas.zoom - 0.75) < 0.0001, "Command and minus takes the step back")
        check(canvas.key("9", code: 25, modifiers: .command) && !canvas.isZoomed, "Command and 9 shows the whole picture")
        var items = AppDelegate.captureItems()
        func item(_ title: String) -> ActionItem? { items.first { $0.title == title } as? ActionItem }
        check(item("Zoom In")?.isEnabled == true && item("Zoom Out")?.isEnabled == false && item("Zoom to Fit")?.isEnabled == false, "the Capture menu offers a closer look, and no way back while there is none to take")
        item("Zoom In")?.fire()
        items = AppDelegate.captureItems()
        check(canvas.isZoomed && item("Zoom Out")?.isEnabled == true && item("Zoom to Fit")?.isEnabled == true, "after a step closer it offers the way back")
        item("Actual Size")?.fire()
        check(canvas.zoom == 0.5 && !canvas.isZoomed, "a small capture is at its actual size when shown whole")
        canvas.setZoom(4, around: nil)
        items = AppDelegate.captureItems()
        check(item("Zoom In")?.isEnabled == false, "at the closest there is no closer")
        main.root.layoutSubtreeIfNeeded()
        pane.zoomed.action?()
        main.root.layoutSubtreeIfNeeded()
        check(!canvas.isZoomed && pane.zoomed.isHidden && pane.hint.stringValue == Tool.select.hint, "a click on the size shows the whole picture again")

        // A capture larger than the window is shown smaller than life, and life size is a step closer.
        canvas.setZoom(3, around: nil)
        let large = library.add(plain(5120, 2880, stripes: true), mode: .screen, source: "Close", scale: 2)
        main.edit(large.id)
        main.root.layoutSubtreeIfNeeded()
        check(pane.editor?.shot.id == large.id && !canvas.isZoomed && canvas.fit < 0.5 && canvas.percent < 100, "another capture opens whole, however close the last one was looked at")
        canvas.showLifeSize()
        check(canvas.zoom == 0.5 && canvas.isZoomed && canvas.percent == 100, "Actual Size shows a large capture as large as it was on screen")
        // Smaller than life a whole screen would have to be shrunk afresh for each size, which takes several
        // frames: while the size changes it is drawn from the smaller copies made beforehand.
        let ready = await until { canvas.halvesReady >= 4 }
        check(ready, "smaller copies of a large capture are made in the background")
        canvas.showAll()
        canvas.finishDrawing()
        let least = canvas.zoom
        var worst = 0.0
        let shrunk = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 {
            let one = CFAbsoluteTimeGetCurrent()
            canvas.scroll(by: 2, precise: true, at: centre)
            worst = max(worst, (CFAbsoluteTimeGetCurrent() - one) * 1000)
        }
        let small = (CFAbsoluteTimeGetCurrent() - shrunk) / 20 * 1000
        print(String(format: "     a whole screen smaller than life changes size in %.2f ms a step, %.2f at worst", small, worst))
        check(canvas.zoom > least && canvas.zoom < 0.5 && small < 8, "smaller than life a whole screen changes size fast enough for every frame of a 120 Hz screen")
        // Between life size and three times, where the pixels are joined up smoothly.
        canvas.setZoom(0.5, around: nil)
        let grown = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 { canvas.scroll(by: 4, precise: true, at: centre) }
        let soft = (CFAbsoluteTimeGetCurrent() - grown) / 20 * 1000
        print(String(format: "     and larger than life in %.2f ms a step", soft))
        check(canvas.zoom > 0.5 && canvas.zoom < 1.5 && soft < 8, "and larger than life as well")
        canvas.finishDrawing()
        check(!canvas.isHurried, "moving the picture changes no size: it is drawn at its best")
        let moved = CFAbsoluteTimeGetCurrent()
        for step in 0..<20 { canvas.pan(by: CGSize(width: step % 2 == 0 ? 9 : -9, height: 2)) }
        let slid = (CFAbsoluteTimeGetCurrent() - moved) / 20 * 1000
        print(String(format: "     and is moved there in %.2f ms a step", slid))
        check(slid < 8, "and moves as fast")
        check(!canvas.isHurried, "and stays at its best")
        canvas.scroll(by: 4, precise: true, at: centre)
        let best = CFAbsoluteTimeGetCurrent()
        canvas.finishDrawing()
        print(String(format: "     at rest it is drawn once more at its best in %.2f ms", (CFAbsoluteTimeGetCurrent() - best) * 1000))
        let drawing = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 { canvas.redraw() }
        let stroke = (CFAbsoluteTimeGetCurrent() - drawing) / 20 * 1000
        print(String(format: "     and a mark drawn on it close up redraws it in %.2f ms", stroke))
        check(stroke < 8, "drawing on a picture looked at closely is as fast as on a whole one")
        canvas.setZoom(4, around: nil)
        canvas.redraw()
        let begin = CFAbsoluteTimeGetCurrent()
        for step in 0..<20 { canvas.pan(by: CGSize(width: step % 2 == 0 ? 7 : -7, height: 3)) }
        let each = (CFAbsoluteTimeGetCurrent() - begin) / 20 * 1000
        print(String(format: "     a whole screen at eight times is moved in %.2f ms a step", each))
        check(each < 8, "a whole screen looked at as closely as can be moves fast enough for every frame of a 120 Hz screen")
        let wheel = CFAbsoluteTimeGetCurrent()
        for step in 0..<20 { canvas.scroll(by: step < 10 ? -6 : 6, precise: true, at: centre) }
        let turn = (CFAbsoluteTimeGetCurrent() - wheel) / 20 * 1000
        print(String(format: "     and changes size in %.2f ms a step", turn))
        check(turn < 8, "and changes size as fast")
        canvas.showAll()
        library.remove(large.id)
        library.remove(shot.id)
        main.root.layoutSubtreeIfNeeded()
    }

    // MARK: Pins and the corner

    private static func pins() {
        let library = Library.shared
        let controller = PinController.shared
        guard let shot = library.shots.first else { check(false, "there is a capture to pin"); return }
        let view = controller.pin(shot.id)
        check(controller.pins.count == 1 && view?.natural == CGSize(width: 300, height: 250), "a pinned capture floats at the size it had on screen")
        check(view?.picture.width == 600 && view?.seeThrough == false, "it is the picture as it now looks, cropped and marked")
        let pin = controller.pins.first
        check(pin?.window.level == .floating && pin?.window.isVisible == true, "above every other window")
        check((pin?.window.frame.origin.x ?? 0) < -10_000, "and in a scratch home far off screen")
        check(pin?.window.collectionBehavior.contains(.canJoinAllSpaces) == true, "it follows to every Space")
        if let view {
            controller.zoom(view, to: 0.5)
            check(pin?.window.frame.size == CGSize(width: 150, height: 125) && controller.pins.first?.zoom == 0.5, "it can be made half the size")
            controller.zoom(view, by: 100)
            check(controller.pins.first?.zoom == PinController.largest, "and no more than four times")
            controller.zoom(view, to: 0.0001)
            check(controller.pins.first?.zoom == PinController.smallest, "nor less than a fifth")
            let titles = controller.menu(for: view).items.map(\.title)
            check(titles == ["Copy", "Save", "Open in Dotsnap", "", "Full Size", "Half Size", "", "Close", "Close All Pins"], "its menu copies, saves, opens, resizes and closes")
            Clipboard.board.clearContents()
            (controller.menu(for: view).items.first as? ActionItem)?.fire()
            check(clipboardSize() == CGSize(width: 600, height: 500), "Copy copies the pinned picture")
            check(view.close.isHidden, "its close button is out of the way")
            view.setHovering(true)
            check(!view.close.isHidden, "until the pointer is on it")
        }
        // A change after pinning leaves the pin as it was: it is a picture, not a view of the capture.
        let window = Trim.shadowed(plain(200, 100), scale: 2) ?? plain(200, 100)
        let second = library.add(window, mode: .window, source: "Notes", scale: 2)
        let clear = controller.pin(second.id)
        check(controller.pins.count == 2 && clear?.seeThrough == true && controller.pins.last?.window.hasShadow == false, "a window pinned with its own shadow gets no second one")
        check(controller.windowNumbers.count == 2, "each pin is a window of its own")
        let hidden = LiveScreen.hidden()
        check(hidden.contains(MainWindow.shared.window.screenNumber ?? 0) && hidden.isDisjoint(with: controller.windowNumbers), "a capture of the screen leaves the app's window out and pinned pictures in")
        // The menu bar item's window can call itself visible and have no number: 1.0 crashed on it at every capture.
        let numberless = [NumberlessWindow(-1), NumberlessWindow(0), NumberlessWindow(Int(UInt32.max) + 7)]
        check(numberless.allSatisfy { $0.isVisible && $0.screenNumber == nil }, "a window with no number has none to give")
        check(AppDelegate.own(numberless + [MainWindow.shared.window], leavingIn: []) == [MainWindow.shared.window.screenNumber ?? 0], "and a capture passes over it")
        numberless.forEach { $0.pretends = false }
        check(controller.pin("no-such-capture") == nil && controller.pins.count == 2, "what is gone cannot be pinned")
        if let clear { controller.close(clear) }
        check(controller.pins.count == 1, "a pin closes by itself")
        controller.closeAll()
        check(controller.pins.isEmpty, "or all at once")
        library.remove(second.id)
        // Pin from the editor.
        MainWindow.shared.root.editor.pinPicture()
        check(controller.pins.count == 1 && MainWindow.shared.root.editor.status.display.text == "PINNED", "the Pin button pins the open capture")
        controller.closeAll()
    }

    private static func card() async {
        let library = Library.shared
        let corner = CardController.shared
        MainWindow.shared.close()
        await until { !MainWindow.shared.isOpen }
        let shot = await Capturer.run(.screen)
        guard let shot, let view = corner.view else { check(false, "a capture taken with the window closed shows in the corner"); return }
        check(view.id == shot.id && corner.windowNumber != nil, "a capture taken with the window closed shows in the corner")
        check(view.frame.width <= CornerCard.longest + CornerCard.padding * 2 && view.frame.height <= CornerCard.tallest + CornerCard.padding * 2, "small enough to be out of the way")
        check(view.copy.isHidden && view.save.isHidden && view.pin.isHidden, "it is only the picture")
        view.setHovering(true)
        check(!view.copy.isHidden && !view.save.isHidden && !view.pin.isHidden && !view.close.isHidden, "until the pointer is on it: then it offers copy, save, pin and close")
        Clipboard.board.clearContents()
        view.copy.action?()
        check(view.said == "COPIED" && clipboardSize() == CGSize(width: 2880, height: 1800), "Copy copies and says so")
        let folder = Preferences.shared.saveFolder
        let before = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count
        view.save.action?()
        check(view.said == "SAVED" && ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count == before + 1, "Save saves and says so")
        let drags = DragSource.shared.started
        if let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            view.onDrag(event)
        }
        check(DragSource.shared.started == drags + 1, "it can be dragged out as a file")
        check(LiveScreen.hidden().contains(corner.windowNumber ?? 0), "it is never in the next capture")
        view.pin.action?()
        check(!corner.isShowing && PinController.shared.pins.count == 1, "Pin pins the capture and puts the card away")
        PinController.shared.closeAll()

        let next = await Capturer.run(.screen)
        check(corner.view?.id == next?.id, "the next capture takes the card's place")
        corner.view?.onOpen()
        check(!corner.isShowing && MainWindow.shared.isOpen && library.selected == next?.id && MainWindow.shared.root.pane == .capture, "a click on it opens the capture to draw on")
        _ = await Capturer.run(.screen)
        check(!corner.isShowing, "with the window open the capture is already in view, so no card")
        corner.show(shot)
        corner.view?.close.action?()
        check(!corner.isShowing, "the card's own button closes it")
    }

    // MARK: The window

    private static func windowAndSettings() {
        let main = MainWindow.shared
        let root = main.root
        let library = Library.shared
        main.show(.settings)
        root.layoutSubtreeIfNeeded()
        check(root.pane == .settings && !root.settings.isHidden && root.editor.isHidden && root.sidebar.settings.isOn, "the gear shows the settings in the picture's place")
        let settings = root.settings
        check(settings.copies.isOn && !settings.saves.isOn && settings.card.isOn && settings.shadows.isOn && settings.updates.isOn, "the switches show the choices")
        settings.saves.press()
        settings.copies.press()
        check(Preferences.shared.savesAfterCapture && !Preferences.shared.copiesAfterCapture, "a switch changes its choice at once")
        settings.saves.press()
        settings.copies.press()
        settings.shadows.press()
        check(!Preferences.shared.windowShadow, "the shadow has its switch")
        settings.shadows.press()
        settings.card.press()
        check(!Preferences.shared.showsCard, "and so does the corner")
        settings.card.press()
        settings.updates.press()
        check(!Preferences.shared.checksForUpdates, "looking for updates can be switched off")
        settings.updates.press()
        check(settings.menuBar.isOn && Preferences.shared.showsMenuBarIcon, "a new home has the app in the menu bar")
        settings.menuBar.press()
        check(!Preferences.shared.showsMenuBarIcon && StatusItemController.shared.item == nil, "the menu bar item can be switched off")
        settings.menuBar.press()
        check(Preferences.shared.showsMenuBarIcon && (StatusItemController.shared.item != nil) == !StatusItemController.disabled, "and on again")
        check(settings.format.title == "PNG" && settings.folder.title == "Saved" && settings.keep.title == "50 captures", "the kind of file, the folder and the number kept are shown")
        check(settings.fields.count == 3 && settings.fields[.window]?.words == "⌥⇧⌘2", "each way to capture has its shortcut field")
        Hotkeys.pretendTaken = [CaptureMode.window.defaultShortcut]
        Hotkeys.apply()
        root.layoutSubtreeIfNeeded()
        check(Hotkeys.standing[.window] == .taken, "a shortcut another app has is marked")
        Hotkeys.pretendTaken = []
        Hotkeys.apply()
        AppMenu.choose(.amber)
        check(Look.accent == Accent.amber.rgb && Preferences.shared.accent == .amber, "the dots can be lit in another colour")
        AppMenu.choose(.violet)
        check(library.shots.count >= 3, "there are captures to clear")
        settings.clearAll.action?()
        root.layoutSubtreeIfNeeded()
        check(library.shots.isEmpty && !settings.clearAll.isEnabled, "Clear History empties the history")
        settings.done.action?()
        check(root.pane == .capture && !root.empty.isHidden && root.editor.isHidden, "with nothing captured the window says how to start")
        check(root.sidebar.rows.isEmpty, "and the list is empty")

        // The menus.
        let menu = AppMenu.build()
        let titles = menu.items.map(\.title)
        check(Array(titles.prefix(3)) == ["Capture Area", "Capture Window", "Capture Whole Screen"], "the menu bar item starts with the three ways to capture")
        check(titles.contains("Copy Last Capture") && titles.contains("Pin Last Capture") && titles.contains("Open Dotsnap") && titles.contains("Open at Login") && titles.last == "Quit Dotsnap", "then the newest capture, the app and its choices")
        check(menu.items.first { $0.title == "Copy Last Capture" }?.isEnabled == false, "with nothing captured there is nothing to copy")
        check(menu.items.first { $0.title == "Colour" }?.submenu?.items.count == 6, "six colours")
        let shot = library.add(plain(200, 100), mode: .area, source: "Test", scale: 2)
        let filled = AppMenu.build()
        check(filled.items.first { $0.title == "Copy Last Capture" }?.isEnabled == true, "with one there is")
        (filled.items.first { $0.title == "Pin Last Capture" } as? ActionItem)?.fire()
        check(PinController.shared.pins.count == 1 && AppMenu.build().items.contains { $0.title == "Close All Pins" }, "pinned from the menu, and closed from it")
        (AppMenu.build().items.first { $0.title == "Close All Pins" } as? ActionItem)?.fire()
        check(PinController.shared.pins.isEmpty, "all pins are closed")
        main.edit(shot.id)
        let capture = AppDelegate.captureItems()
        check(capture.first?.title == "Save" && capture.first?.isEnabled == true && capture.contains { $0.title == "Crop" }, "the Capture menu saves, pins and chooses tools for the open capture")
        (capture.first { $0.title == "Box" } as? ActionItem)?.fire()
        check(root.editor.editor?.tool == .box, "a tool chosen from the menu is chosen")
        check(NSApp.mainMenu?.items.map(\.title) == ["Dotsnap", "File", "Edit", "Capture", "Window"], "the menu bar has the app's five menus")
        check(StatusItemController.shared.item == nil, "a scratch home puts nothing in the menu bar")
        let icon = StatusItemController.icon()
        check(icon.isTemplate && icon.size == CGSize(width: 18, height: 18), "the menu bar picture is a template the menu bar inks")
        main.close()
        check(!main.isOpen, "the window closes")
    }

    // MARK: The list

    /// The words for a date, made with formatters of their own: what a list that shares two has to come to.
    private static func whenAfresh(_ date: Date, now: Date) -> String {
        let time = DateFormatter(), day = DateFormatter()
        time.dateFormat = "HH:mm"
        day.dateFormat = "d MMM"
        if Calendar.current.isDate(date, inSameDayAs: now) { return "Today \(time.string(from: date))" }
        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now), Calendar.current.isDate(date, inSameDayAs: yesterday) { return "Yesterday \(time.string(from: date))" }
        return "\(day.string(from: date)) \(time.string(from: date))"
    }

    private static func dates() {
        let zone = NSTimeZone.default
        defer { NSTimeZone.default = zone }
        let hours: [Double] = [0, 0.001, 0.5, 6, 12, 23.9, 24, 24.1, 30, 47.9, 48, 49, 24 * 9, 24 * 200, 24 * 400]
        for name in ["America/Toronto", "Asia/Kolkata", "Pacific/Kiritimati", "UTC"] {
            guard let other = TimeZone(identifier: name) else { continue }
            NSTimeZone.default = other
            let midnight = Calendar.current.startOfDay(for: Date())
            // A minute either side of midnight, and an ordinary moment.
            let formats = ShotWords.Formats()
            let same = [midnight.addingTimeInterval(-60), midnight, midnight.addingTimeInterval(60), Date()].allSatisfy { now in
                hours.allSatisfy { ShotWords.when(now.addingTimeInterval(-$0 * 3600), now: now, with: formats) == whenAfresh(now.addingTimeInterval(-$0 * 3600), now: now) }
            }
            check(same, "every date reads as it should in \(name), at midnight too")
        }
        NSTimeZone.default = zone
        let midnight = Calendar.current.startOfDay(for: Date()), late = midnight.addingTimeInterval(-60)
        check(ShotWords.when(late, now: late).hasPrefix("Today ") && ShotWords.when(late, now: midnight).hasPrefix("Yesterday "), "what was today is yesterday from midnight on")
    }

    /// What the small copy of a capture has to look like, worked out from nothing.
    private static func right(_ shot: Shot, _ picture: CGImage) -> [UInt8]? {
        Render.thumb(shot, picture: picture)?.bytes()
    }

    private static func smallFile(_ id: String) -> URL {
        Library.shared.folder.appendingPathComponent("\(id).small.png")
    }

    /// The picture a drag of a capture shows.
    private static func dragged(_ id: String) -> CGImage? {
        let item = DragSource.shared.item(for: id, frame: CGRect(x: 0, y: 0, width: 62, height: 42))
        return (item?.imageComponents?.first?.contents as? NSImage)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// The rows of the list and their small pictures.
    private static func list() async {
        dates()
        let library = Library.shared
        let main = MainWindow.shared
        let sidebar = main.root.sidebar
        library.clear()
        main.show(.capture)

        // Rows are kept for as long as their captures are.
        let half = CGSize(width: 1600, height: 1000)
        func scene(_ index: Int, _ size: CGSize) -> CGImage {
            Dots.bitmap(size: size, scale: 1) { context in
                for x in 0..<16 {
                    for y in 0..<10 {
                        context.setFillColor(RGB(UInt32((x * 15 + index * 40) % 256) << 16 | UInt32(y * 25) << 8 | UInt32((x * y * 7 + index * 90) % 256)).cg())
                        context.fill(CGRect(x: CGFloat(x) * size.width / 16, y: CGFloat(y) * size.height / 10, width: size.width / 16, height: size.height / 10))
                    }
                }
            }!
        }
        var pictures: [String: CGImage] = [:]
        @discardableResult func take(_ index: Int, _ size: CGSize) -> Shot {
            let picture = scene(index, size)
            let shot = library.add(picture, mode: .window, source: "Row \(index)", scale: 2)
            pictures[shot.id] = picture
            return shot
        }
        for index in 0..<14 { take(index, half) }
        main.root.layoutSubtreeIfNeeded()
        check(library.shots.allSatisfy { shot in sidebar.rows.first { $0.id == shot.id }?.picture?.bytes() == right(shot, pictures[shot.id]!) }, "every row has its own capture's small picture")
        library.flush()
        check(library.shots.allSatisfy { PictureFile.read(smallFile($0.id))?.bytes() == right($0, pictures[$0.id]!) }, "and so has its file")

        let before = sidebar.rows
        let added = take(20, half)
        check(sidebar.rows.count == 15 && sidebar.rows.first?.id == added.id && zip(sidebar.rows.dropFirst(), before).allSatisfy { $0 === $1 }, "a new capture adds its own row and leaves the others be")
        library.remove(before[3].id)
        let left = before.filter { $0 !== before[3] }
        check(before[3].superview == nil && zip(sidebar.rows.dropFirst(), left).allSatisfy { $0 === $1 } && sidebar.rows.count == 14, "a deleted one takes away its own")
        main.root.layoutSubtreeIfNeeded()
        check(sidebar.rows.first?.superview?.subviews == sidebar.rows, "the rows are read out in the order they are shown")
        check(zip(sidebar.rows, sidebar.rows.dropFirst()).allSatisfy { $0.frame.maxY + 2 == $1.frame.minY }, "and stand one under the other")
        var follows = true
        for (row, shot) in zip(sidebar.rows, library.shots) {
            _ = row.accessibilityPerformPress()
            follows = follows && library.selected == shot.id && sidebar.rows.filter(\.selected).map(\.id) == [shot.id]
            follows = follows && row.name.stringValue == shot.title && row.accessibilityLabel() == "\(shot.title), \(Sidebar.facts(for: shot))"
        }
        check(follows, "each row still chooses, shows and names its own capture")
        // A list left standing says "Yesterday" by itself the next time it is written.
        if let row = sidebar.rows.first {
            row.facts.stringValue = "Today 00:00"
            sidebar.refresh()
            check(row.facts.stringValue == Sidebar.facts(for: library.shots[0]), "and a row's words are put right whenever the list is written again")
        }

        // A Hide while the disk is slow: the old small copy is still there, and must not be seen again.
        let rows = library.shots
        library.flush()
        var stale = 0
        for (step, old) in rows.prefix(5).enumerated() {
            library.inLine { Thread.sleep(forTimeInterval: 0.25) }
            var shot = old
            shot.marks = [Mark(kind: .hide, a: CGPoint(x: 100, y: 100), b: CGPoint(x: 1500, y: 900), weight: 3, style: step % 2 == 0 ? .pixelate : .blur)]
            library.update(shot)
            let wanted = right(shot, pictures[shot.id]!)
            let there = FileManager.default.fileExists(atPath: smallFile(shot.id).path)
            let shown = sidebar.rows.first { $0.id == shot.id }?.picture
            if !there || shown?.bytes() != wanted || dragged(shot.id)?.bytes() != wanted || library.thumb(shot.id)?.bytes() != wanted { stale += 1 }
            library.flush()
        }
        check(stale == 0, "with a slow disk neither the list nor a drag shows what was just hidden")
        library.clear()
        await jumble(scene)
        await watched(scene)
        library.clear()
        library.add(plain(200, 100), mode: .area, source: "Test", scale: 2)
        main.show(.capture)
        main.close()
    }

    /// What is on disk at one moment, as an app opened then would find it.
    private final class Moments: @unchecked Sendable { var all: [(index: Data?, small: [String: Data])] = [] }

    /// Hundreds of changes in no order at all, with a disk that is slow now and then. Whatever happens first,
    /// a small copy goes with its capture's marks: in the list, in a drag, and on disk at every moment.
    private static func jumble(_ scene: (Int, CGSize) -> CGImage) async {
        let library = Library.shared
        let root = MainWindow.shared.root
        let sidebar = root.sidebar
        // Nothing open: the list is what is looked at.
        root.show(.welcome)
        var seed = UInt64.random(in: 1...9999)
        let named = seed
        func random(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(below))
        }
        var pictures: [String: CGImage] = [:], known: [String: [UInt8]] = [:], past: [String: [Shot]] = [:]
        var taken = 0
        func take() {
            taken += 1
            let picture = scene(taken, random(3) == 0 ? CGSize(width: 1600, height: 1000) : CGSize(width: 240, height: 150))
            let shot = library.add(picture, mode: .screen, source: "", scale: 1)
            pictures[shot.id] = picture
        }
        func wanted(_ shot: Shot) -> [UInt8]? {
            // A mark's own id says which it is.
            let key = "\(shot.id) \(shot.marks.map { "\($0.id) \($0.style)" }) \(String(describing: shot.crop))"
            if let made = known[key] { return made }
            let made = pictures[shot.id].flatMap { right(shot, $0) }
            known[key] = made
            return made
        }
        let folder = library.folder
        let moments = Moments()
        func look() {
            library.inLine {
                var small: [String: Data] = [:]
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".small.png") {
                    small[String(name.dropLast(10))] = try? Data(contentsOf: folder.appendingPathComponent(name))
                }
                moments.all.append((try? Data(contentsOf: folder.appendingPathComponent("captures.json")), small))
            }
        }
        for _ in 0..<8 { take() }
        var wrong = 0, seen = 0, wells = 0, drags = 0
        for _ in 0..<600 {
            if random(4) == 0 {
                let pause = Double(random(12)) / 1000
                library.inLine { Thread.sleep(forTimeInterval: pause) }
            }
            let old = library.shots[random(library.shots.count)]
            var shot = old
            let side = CGFloat(old.width)
            switch random(10) {
            case 0...3:
                let at = CGPoint(x: Double(random(old.width / 2)), y: Double(random(old.height / 2)))
                shot.marks.append(Mark(kind: .hide, a: at, b: CGPoint(x: at.x + side / 3, y: at.y + side / 4), style: random(2) == 0 ? .pixelate : .blur))
            case 4: shot.crop = random(2) == 0 ? nil : CGRect(x: 0, y: 0, width: old.width / (1 + random(3)), height: old.height / 2)
            case 5, 6: if let last = past[old.id]?.popLast() { shot = last }
            case 7: if random(3) == 0, library.shots.count > 4 { library.remove(old.id); take() }
            default: break
            }
            if shot != old, library.shot(old.id) != nil {
                if random(3) != 0 { past[old.id, default: []].append(old) }
                library.update(shot)
            }
            look()
            // Now and then the app comes to rest for a moment, or a drag is begun.
            if random(3) == 0 { try? await Task.sleep(for: .milliseconds(random(6))) }
            for shot in library.shots {
                // One whose picture has left the memory and is not on the slow disk yet has none for now, as in a drag.
                guard let picture = sidebar.rows.first(where: { $0.id == shot.id })?.picture else { wells += 1; continue }
                seen += 1
                if picture.bytes() != wanted(shot) { wrong += 1 }
            }
            if random(12) == 0, let shot = library.shot(old.id), let picture = dragged(shot.id) {
                drags += 1
                if picture.bytes() != wanted(shot) { wrong += 1 }
            }
            look()
        }
        check(wrong == 0 && seen > 500 && drags > 0, "six hundred changes in no order (\(named)): no small picture shows a capture as it was before (\(seen) looked at, \(wells) without, \(drags) dragged, \(wrong) wrong)")
        library.flush()
        sidebar.refresh()
        check(library.shots.allSatisfy { shot in sidebar.rows.first { $0.id == shot.id }?.picture?.bytes() == wanted(shot) }, "at rest every row has its picture, as the capture is now")
        library.flush()
        check(library.shots.allSatisfy { PictureFile.read(smallFile($0.id))?.bytes() == wanted($0) }, "and so has its file")
        // The app quits, or stops dead, at any of these moments, and is opened again.
        var files = 0, misfits = 0
        var checked: Set<Data> = []
        for moment in moments.all {
            guard let index = moment.index, let shots = try? JSONDecoder().decode([Shot].self, from: index) else { misfits += 1; continue }
            for (id, data) in moment.small {
                files += 1
                guard let shot = shots.first(where: { $0.id == id }), let pixels = wanted(shot) else { misfits += 1; continue }
                // The same file with the same marks was looked at before.
                guard checked.insert(data + Data((shot.marks.map(\.id).joined() + String(describing: shot.crop) + id).utf8)).inserted else { continue }
                let picture = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                if picture?.bytes() != pixels { misfits += 1 }
            }
        }
        check(files > 1000 && misfits == 0, "opened again after stopping at any of \(moments.all.count) moments, the app finds no small file that does not go with the marks (\(files) looked at, \(misfits) wrong)")
        library.clear()
    }

    /// The small file and the marks it was found with, one entry for each pair ever seen.
    private final class Pairs: @unchecked Sendable {
        var all: Set<[Data]> = []
        var looks = 0
        var done = false, over = false
    }

    /// The disk watched without a pause while marks are drawn, to see what is there between two steps.
    private static func watched(_ scene: (Int, CGSize) -> CGImage) async {
        let library = Library.shared
        let picture = scene(3, CGSize(width: 240, height: 150))
        var shot = library.add(picture, mode: .screen, source: "", scale: 1)
        library.flush()
        let index = library.folder.appendingPathComponent("captures.json"), small = smallFile(shot.id)
        let pairs = Pairs(), lock = NSLock()
        Thread.detachNewThread {
            while !lock.withLock({ pairs.done }) {
                autoreleasepool {
                    // Marks that are the same before and after are those the file in between was there with.
                    guard let marks = try? Data(contentsOf: index), let file = try? Data(contentsOf: small), marks == (try? Data(contentsOf: index)) else { return }
                    lock.withLock {
                        pairs.looks += 1
                        pairs.all.insert([marks, file])
                    }
                }
            }
            lock.withLock { pairs.over = true }
        }
        var wanted: [[String]: [UInt8]] = [[]: right(shot, picture) ?? []]
        // Three hundred changes, and more for as long as a busy Mac leaves the watching thread behind.
        for step in 1...5000 where step <= 300 || lock.withLock({ pairs.all.count }) <= 100 {
            shot.marks = [Mark(kind: .hide, a: CGPoint(x: step % 200, y: step % 100), b: CGPoint(x: step % 200 + 30, y: step % 100 + 40))]
            wanted[shot.marks.map(\.id)] = right(shot, picture)
            library.update(shot)
            _ = library.thumb(shot.id)
            library.flush()
        }
        lock.withLock { pairs.done = true }
        await until { lock.withLock { pairs.over } }
        let wrong = pairs.all.filter { pair in
            guard let marks = (try? JSONDecoder().decode([Shot].self, from: pair[0]))?.first?.marks.map(\.id) else { return true }
            let seen = CGImageSourceCreateWithData(pair[1] as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            return seen == nil || seen?.bytes() != wanted[marks]
        }.count
        check(pairs.all.count > 100 && wrong == 0, "nor is there one between two steps of the writing (\(pairs.looks) looks, \(pairs.all.count) states, \(wrong) wrong)")
        library.clear()
    }

    /// Settings says how much room the captures take, and nobody waits for a capture to be packed for it.
    private static func room() async {
        let main = MainWindow.shared
        let library = Library.shared
        let settings = main.root.settings
        func words() -> String { settings.historyRow?.name.stringValue ?? "" }
        func file(_ shot: Shot) -> URL { library.folder.appendingPathComponent("\(shot.id).png") }
        func written(_ shot: Shot) -> Bool { FileManager.default.fileExists(atPath: file(shot).path) }
        func right(_ count: String) -> String { "\(count), \(Words.size(folderBytes()))" }
        /// Nothing is written until it is signalled, or for five seconds: whoever waits for a file gets it, and is found out.
        func slowDisk() -> DispatchSemaphore {
            let go = DispatchSemaphore(value: 0)
            library.inLine { _ = go.wait(timeout: .now() + 5) }
            return go
        }
        library.clear()
        main.show(.settings)
        check(words() == "Nothing kept yet", "with nothing kept Settings says so")

        // Two large captures one after the other, with Settings open: each is counted at once and packs on its own.
        let disk = slowDisk()
        let first = library.add(noise(3000, 2000, seed: 7), mode: .area, source: "Test", scale: 2)
        check(!written(first) && words() == "1 capture", "a capture is counted in Settings before it is packed, and no room is claimed for it yet")
        let second = library.add(noise(3000, 2000, seed: 8), mode: .area, source: "Test", scale: 2)
        check(!written(second) && words() == "2 captures", "and the next one too")
        disk.signal()
        var least = Int64.max
        let told = await until {
            if words().contains(",") { least = min(least, settings.room?.bytes ?? 0) }
            return written(second) && words() == right("2 captures")
        }
        let pictures = [first, second].reduce(0) { $0 + Int64((try? Data(contentsOf: file($1)))?.count ?? 0) }
        check(told, "the room is said once both are written")
        check(least >= pictures, "and the room of the first alone, known in between, is never shown")

        // The same captures again keep their number on show while it is counted anew.
        library.flush()
        await until { words() == right("2 captures") }
        let shown = words()
        settings.refresh()
        check(words() == shown, "asked again, the number stays where it is")

        // A small copy that comes long after its capture, with nothing said about it.
        let late = library.folder.appendingPathComponent("late.small.png")
        DispatchQueue.global().async { try? Data(count: 5_000_000).write(to: late, options: .atomic) }
        let more = await until { FileManager.default.fileExists(atPath: late.path) && words() != shown && words() == right("2 captures") }
        check(more, "a file that comes late is counted when it comes")
        try? FileManager.default.removeItem(at: late)
        let less = await until { words() == right("2 captures") }
        check(less, "and no more once it is gone")

        library.remove(second.id)
        check(words() == "1 capture", "a number for captures that are gone is taken away at once")
        let fresh = await until { !written(second) && words() == right("1 capture") }
        check(fresh, "and the new one follows")
        library.clear()
        check(words() == "Nothing kept yet", "an emptied history has no room to speak of")
        await wait(0.1)
        check(words() == "Nothing kept yet", "nor when a late answer comes")

        // Closed on Settings, a capture is not waited for either, and the app quits the moment it is taken.
        main.close()
        let busy = slowDisk()
        let last = library.add(noise(3000, 2000, seed: 9), mode: .area, source: "Test", scale: 2)
        check(!written(last), "with the window closed on Settings nobody waits for a capture either")
        busy.signal()
        NSApp.delegate?.applicationWillTerminate?(Notification(name: NSApplication.willTerminateNotification))
        let index = (try? Data(contentsOf: library.folder.appendingPathComponent("captures.json"))) ?? Data()
        check(PictureFile.read(file(last))?.width == 3000 && (try? JSONDecoder().decode([Shot].self, from: index))?.first?.id == last.id, "quitting right after a capture still leaves all of it on disk")
        Hotkeys.apply()
        main.show()
        let again = await until { words() == right("1 capture") }
        check(main.root.pane == .settings && again, "opened again, Settings has the room right")
        library.clear()
        main.close()
    }

    /// The page a new user sees first, and the same permissions in Settings.
    private static func welcome() {
        let main = MainWindow.shared
        let root = main.root
        check(Preferences.shared.welcomed && AppDelegate.firstPane == nil, "whoever has taken a capture needs no welcome any more")
        Preferences.shared.welcomed = false
        Permission.override = .denied
        FolderAccess.override = .unasked
        main.show(AppDelegate.firstPane)
        root.layoutSubtreeIfNeeded()
        let pane = root.welcome
        check(root.pane == .welcome && !pane.isHidden && root.empty.isHidden && root.editor.isHidden && root.settings.isHidden, "the first time, the window says what macOS will ask about")
        check(Permission.requests == 0 && FolderAccess.requests == 0, "showing it asks macOS nothing")
        check(pane.screen.name.stringValue == "Screen recording" && pane.screen.need.stringValue == "NEEDED", "the screen is named, and said to be needed")
        check(pane.folder.name.stringValue == "Desktop folder" && pane.folder.need.stringValue == "OPTIONAL", "the folder captures are saved in is named, and said to be optional")
        check(pane.screen.why.stringValue.contains("only when you press") && pane.folder.why.stringValue.contains("save captures"), "each says what it is for")
        check(pane.screen.control.words == "Allow" && pane.folder.control.words == "Allow" && !pane.screen.control.allowed && !pane.folder.control.allowed, "each has a button that allows it")
        let frame = main.window.frame
        for size in [MainWindow.smallest, CGSize(width: 1180, height: 760)] {
            main.window.setFrame(CGRect(origin: frame.origin, size: size), display: true)
            root.layoutSubtreeIfNeeded()
            pane.layoutSubtreeIfNeeded()
            let card = pane.screen.superview?.frame ?? .zero
            let inside = pane.subviews.filter { !$0.isHidden }.allSatisfy { $0.frame.minY >= 16 && $0.frame.maxY <= pane.bounds.height - 16 } && pane.bounds.insetBy(dx: 20, dy: 0).contains(card)
            let row = pane.screen
            let apart = row.why.frame.maxX <= row.control.frame.minX && row.why.frame.maxY <= row.bounds.height && row.need.frame.maxX <= row.control.frame.minX
            check(inside && apart, "the page fits a window of \(Int(size.width)) by \(Int(size.height)), with nothing over anything else")
        }
        main.window.setFrame(frame, display: true)
        pane.screen.control.button.action?()
        check(Permission.requests == 1 && FolderAccess.requests == 0 && pane.screen.control.words == "Open System Settings", "the screen's button asks macOS, once; after that it leads to System Settings")
        pane.screen.control.button.action?()
        check(Permission.requests == 1, "macOS is not asked a second time")
        Permission.override = .granted
        pane.refresh()
        check(pane.screen.control.words == "Allowed" && pane.screen.control.button.isHidden && pane.screen.control.allowed, "once macOS says yes, the page says Allowed")
        pane.folder.control.button.action?()
        check(FolderAccess.requests == 1 && Permission.requests == 1, "the folder's button asks about the folder, and nothing else")
        FolderAccess.override = .granted
        pane.refresh()
        check(pane.folder.control.words == "Allowed" && pane.folder.control.allowed, "a yes shows there too")
        FolderAccess.override = .denied
        pane.refresh()
        check(pane.folder.control.words == "Not allowed, Open System Settings" && !pane.folder.control.allowed, "a no is said plainly, with the way to System Settings")
        pane.folder.control.button.action?()
        check(FolderAccess.requests == 1, "after a no, macOS is not asked again")
        FolderAccess.override = .free
        pane.refresh()
        check(pane.folder.name.stringValue == "Save folder" && pane.folder.control.words == "Not needed" && pane.folder.control.allowed, "a folder macOS does not guard needs nothing, and the page says so")

        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        check(FolderAccess.guarded(desktop)?.name == "Desktop" && FolderAccess.guarded(desktop.appendingPathComponent("Shots/2026"))?.name == "Desktop", "the Desktop and folders inside it are known to be guarded")
        check(FolderAccess.guarded(URL(fileURLWithPath: desktop.path + " Pictures")) == nil && FolderAccess.guarded(URL(fileURLWithPath: "/tmp/Shots")) == nil, "a folder beside it, or anywhere else, is not")

        FolderAccess.override = .unasked
        main.show(.settings)
        root.layoutSubtreeIfNeeded()
        let settings = root.settings
        check(settings.screenAccess.words == "Allowed" && settings.folderAccess.words == "Allow", "Settings shows the same two, and where each stands")
        Permission.override = .denied
        FolderAccess.override = .denied
        settings.refresh()
        check(settings.screenAccess.words == "Open System Settings" && settings.folderAccess.words == "Not allowed, Open System Settings", "and follows what macOS says")
        check(Permission.requests == 1 && FolderAccess.requests == 1, "looking at Settings asks macOS nothing")

        main.show(.welcome)
        pane.start.action?()
        check(Preferences.shared.welcomed && root.pane == .capture && pane.isHidden, "Get Started is remembered, and the window goes on to the captures")
        Permission.override = nil
        FolderAccess.override = nil
        // As on a Mac that was never asked, for the checks that follow.
        Preferences.shared.setNote(nil, for: "askedScreen")
        main.close()
    }

    private static func permission() async {
        guard let source else { return }
        let library = Library.shared
        let before = (library.shots.count, source.grabs)
        Permission.override = .denied
        MainWindow.shared.close()
        let shot = await Capturer.run(.screen)
        check(shot == nil && library.shots.count == before.0 && source.grabs == before.1, "when macOS has said no, nothing is captured and nothing is tried")
        check(MainWindow.shared.isOpen && MainWindow.shared.root.pane == .permission && !MainWindow.shared.root.permission.isHidden, "the window says so, and where the switch is")
        let area = await Capturer.run(.area)
        check(area == nil && !OverlayController.shared.isOpen, "no choosing is shown either")
        check(Permission.requests == 1, "and macOS is not asked by itself")
        let pane = MainWindow.shared.root.permission
        check(pane.ask.title == "Ask macOS" && !pane.open.isHidden, "there is a button to ask, and one for System Settings")
        pane.ask.action?()
        check(Permission.requests == 2 && pane.ask.title == "Open System Settings" && pane.open.isHidden, "only that button asks, once; after that it leads to System Settings")
        var refused = false
        do { _ = try await source.grab(MadeUpScreen.screen) } catch { if case CaptureError.notAllowed = error { refused = true } }
        check(refused, "the screen itself refuses too")
        Permission.override = nil
        pane.onDone()
        check(MainWindow.shared.root.pane == .capture, "once allowed, the window goes back to the captures")
        let after = await Capturer.run(.screen)
        check(after != nil, "and captures work again")
        CardController.shared.dismiss()
        MainWindow.shared.close()
    }

    private static func timing() {
        let screen = MadeUpScreen()
        let picture = screen.whole()
        var shot = Shot(mode: .screen, width: picture.width, height: picture.height, scale: 2)
        shot.marks = Demo.browserMarks()
        let veil = Veil(picture)
        _ = Render.image(shot, picture: picture, veil: veil)
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5 { _ = Render.image(shot, picture: picture, veil: veil) }
        let each = (CFAbsoluteTimeGetCurrent() - start) / 5 * 1000
        print(String(format: "     a whole screen with seven marks is drawn in %.1f ms", each))
        check(each < 400, "a whole screen with marks is drawn at full size in well under half a second")
        // An arrow costs what it covers, not what the picture measures.
        var large = Shot(mode: .screen, width: 5120, height: 2880, scale: 2)
        large.marks = (0..<12).map { Mark(kind: .arrow, a: CGPoint(x: 300 + $0 * 300, y: 400), b: CGPoint(x: 500 + $0 * 290, y: 500 + $0 * 40), weight: $0 % 3 + 1) }
        var arrows = 0.0
        _ = Dots.bitmap(size: large.full.size, scale: 1) { context in
            Render.marks(large, veil: veil, in: context)
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<3 { Render.marks(large, veil: veil, in: context) }
            arrows = (CFAbsoluteTimeGetCurrent() - start) / 3 * 1000
        }
        print(String(format: "     twelve arrows on a 5K screen are drawn in %.1f ms", arrows))
        check(arrows < 100, "arrows on a large screen are drawn without working out the whole screen for each")
        let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        let editor = Editor(shot: shot, picture: picture, veil: veil)
        canvas.editor = editor
        canvas.layoutSubtreeIfNeeded()
        canvas.redraw()
        let begin = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 { canvas.redraw() }
        let frame = (CFAbsoluteTimeGetCurrent() - begin) / 20 * 1000
        print(String(format: "     the picture in the window is redrawn in %.2f ms", frame))
        check(frame < 12, "while drawing, the picture in the window is redrawn fast enough for every frame of a 60 Hz screen")
    }

    // MARK: About

    private static func about() async {
        let about = AboutWindowController.shared
        let item = NSApp.mainMenu?.items.first?.submenu?.items.first as? ActionItem
        check(item?.title == "About Dotsnap", "the Dotsnap menu begins with About Dotsnap")
        item?.fire()
        guard let window = about.window, let view = about.view else {
            check(false, "About Dotsnap opens the About window")
            return
        }
        view.layoutSubtreeIfNeeded()
        check(about.isOpen && window.title == "About Dotsnap", "and it opens a window of the app's own")
        check(window.frame.origin.x < -10_000, "which in a scratch home is off every screen")
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        check(view.title.stringValue == "Dotsnap" && view.caption.stringValue == "Version \(version) (\(build))", "it says the name, the version and the build (\(view.caption.stringValue))")
        check(view.summary.stringValue.hasPrefix("Screenshots you can mark up and pin."), "what the app is for")
        let said = Dictionary(zip(view.names.map(\.stringValue), view.values.map(\.stringValue)), uniquingKeysWith: { first, _ in first })
        check(view.names.map(\.stringValue) == ["Developer", "Licence", "Requires", "Website", "Source"], "then five lines: developer, licence, what it requires, website and source")
        check(said["Developer"] == "ysrdevs", "the developer is named as the licence names them")
        check(said["Licence"] == "MIT, free and open source", "the licence is MIT")
        check(said["Requires"] == "macOS 14 or later, Apple silicon", "it requires what the Info.plist says (\(said["Requires"] ?? "nothing"))")
        check(said["Website"] == "dotsnap.app" && said["Source"] == "github.com/ysrdevs/dotsnap", "the website and the source are given as addresses")
        check(view.privacy.stringValue.contains("Pictures stay on this Mac") && view.privacy.stringValue.contains("no analytics"), "it says pictures stay on this Mac")
        check(view.copyright.stringValue == "© 2026 ysrdevs", "and whose it is")
        check((info["NSHumanReadableCopyright"] as? String)?.hasPrefix("© 2026 ysrdevs") == true, "the Finder's Get Info names the developer too")
        let lines = [view.title, view.caption, view.copyright] + view.names + view.values
        check(lines.allSatisfy { $0.intrinsicContentSize.width <= $0.frame.width + 0.5 }, "no line is cut short")
        let buttons = view.links + [view.done!]
        check(abs(view.fittingHeight - window.frame.height) < 0.5 && buttons.allSatisfy { view.bounds.insetBy(dx: 15, dy: 13).contains($0.frame) }, "the window is as tall as what it says, with its buttons inside it")
        check(view.links.last.map { $0.frame.maxX + 8 <= view.done.frame.minX } ?? false, "and the three links leave OK its room")

        var opened: [URL] = []
        let real = About.open
        About.open = { opened.append($0) }
        view.links.forEach { $0.press() }
        About.open = real
        check(opened.map(\.absoluteString) == ["https://dotsnap.app", "https://github.com/ysrdevs/dotsnap", "https://github.com/ysrdevs/dotsnap/blob/main/LICENSE"], "Website, Source Code and Licence each open their page (\(opened.map(\.absoluteString).joined(separator: " ")))")

        about.show()
        check(about.window === window && NSApp.windows.filter { $0 is AboutWindow && $0.isVisible }.count == 1, "asked for again, it is the same window")
        check(window.screenNumber.map { AppDelegate.own(NSApp.windows, leavingIn: []).contains($0) } ?? true, "a capture leaves the About window out of the picture")
        let before = Preferences.shared.accent
        AppMenu.choose(.amber)
        check(view.done.accent == Accent.amber.rgb, "another colour lights its button at once")
        AppMenu.choose(before)

        check(!window.press(key: 0) && about.isOpen, "a letter does nothing to it")
        view.done.press()
        check(!window.isVisible, "OK puts it away")
        let gone = await until { about.window == nil }
        check(gone, "and nothing of it is kept")
        for (key, name) in [(UInt16(53), "Escape"), (36, "Return")] {
            about.show()
            let shown = about.isOpen
            about.window?.press(key: key)
            let closed = await until { about.window == nil }
            check(shown && closed, "\(name) puts it away too")
        }
        about.show()
        about.window?.press(key: 13, modifiers: .command)
        let closed = await until { about.window == nil }
        check(closed, "and so does ⌘W")

        let menu = AppMenu.build()
        let barItem = menu.items.first { $0.title == "About Dotsnap" } as? ActionItem
        barItem?.fire()
        check(about.isOpen, "the menu bar item's About Dotsnap opens it as well")
        about.close()
        let last = await until { about.window == nil }
        check(last, "and it is put away again")
    }

    /// The small picture with the first mark on it is drawn on a bare one made beforehand. It has to be used,
    /// be the same to the byte as one drawn from the whole picture, and never be a picture of anything else.
    private static func firstMark() async {
        let library = Library.shared
        let main = MainWindow.shared
        let canvas = main.root.editor.canvas
        func bytes(_ image: CGImage?) -> [UInt8] {
            guard let image, let data = image.dataProvider?.data else { return [] }
            return [UInt8](UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data)))
        }
        func bare(_ shot: Shot, _ picture: CGImage) -> (frame: CGRect, image: CGImage)? {
            var bare = shot
            bare.marks = []
            return Render.thumb(bare, picture: picture).map { (shot.frame.integral, $0) }
        }
        /// Whether a capture's small picture is what drawing it from nothing gives.
        func same(_ shot: Shot, _ picture: CGImage, _ veil: Veil?) -> Bool {
            let quick = bytes(Render.thumb(shot, picture: picture, veil: veil))
            return !quick.isEmpty && quick == bytes(Render.thumb(shot, picture: picture))
        }

        // Every kind of mark, whole and cropped, large, small, long, and with clear parts.
        let screen = MadeUpScreen().whole()
        let clear = Trim.shadowed(plain(900, 610, stripes: true), scale: 2) ?? plain(900, 610)
        for (name, picture) in [("a whole screen", screen), ("a window with its shadow", clear), ("a capture smaller than a small picture", plain(203, 97, stripes: true)), ("a long strip", plain(2999, 41, stripes: true))] {
            let w = CGFloat(picture.width), h = CGFloat(picture.height)
            var wrong: [String] = []
            for crop in [nil, CGRect(x: (w * 0.1).rounded(), y: (h * 0.2).rounded(), width: (w * 0.63).rounded(), height: (h * 0.57).rounded())] {
                var shot = Shot(mode: .screen, width: picture.width, height: picture.height, scale: 2)
                shot.crop = crop
                let veil = Veil(picture)
                veil.small = bare(shot, picture)
                if !same(shot, picture, veil) { wrong.append("no marks") }
                for kind in [Mark.Kind.arrow, .line, .box, .text, .highlight, .hide, .step] {
                    for style in kind == .hide ? Mark.HideStyle.allCases : [.pixelate] {
                        var mark = Mark(kind: kind, a: CGPoint(x: w * 0.15, y: h * 0.25), b: CGPoint(x: w * 0.55, y: h * 0.7), ink: .orange, weight: 2)
                        mark.style = style
                        mark.text = "Words"
                        mark.number = 3
                        shot.marks.append(mark)
                        if !same(shot, picture, veil) { wrong.append("\(kind) \(crop == nil ? "whole" : "cropped")") }
                    }
                }
            }
            check(wrong.isEmpty, "\(name): the small picture drawn on the one made beforehand is to the byte what drawing it from nothing gives\(wrong.isEmpty ? "" : ": \(wrong)")")
        }

        // It is used where it fits, and only there.
        var shot = Shot(mode: .screen, width: screen.width, height: screen.height, scale: 2)
        let veil = Veil(screen)
        let size = Render.thumb(shot, picture: screen).map { ($0.width, $0.height) } ?? (1, 1)
        veil.small = (shot.frame.integral, plain(size.0, size.1, .black))
        func isBlack(_ picture: CGImage, side: CGFloat = 320) -> Bool {
            bytes(Render.thumb(shot, picture: picture, veil: veil, side: side)).enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 }
        }
        check(isBlack(screen), "the one made beforehand is what the small picture is drawn on")
        check(!isBlack(screen, side: 200), "but not for a small picture of another size")
        check(!isBlack(MadeUpScreen().whole()), "nor of another picture")
        shot.crop = CGRect(x: 0, y: 0, width: screen.width / 2, height: screen.height / 2)
        check(!isBlack(screen), "nor of another part")

        // In the window: one is made for each capture that is opened, after the smaller copies.
        main.show(.capture)
        let first = library.add(plain(5120, 2880, stripes: true), mode: .screen, source: "First", scale: 2)
        main.edit(first.id)
        main.root.layoutSubtreeIfNeeded()
        guard let editor = canvas.editor, editor.shot.id == first.id, library.veil(first.id) === editor.veil else { check(false, "the list and the editor share one veil"); return }
        func stands(_ what: String) {
            check(library.shot(first.id) == editor.shot && same(editor.shot, editor.picture, library.veil(first.id)), "\(what): the list's picture is to the byte what drawing it from nothing gives")
        }
        func draw(_ tool: Tool, _ from: CGPoint, _ to: CGPoint) {
            editor.selected = nil
            editor.tool = tool
            canvas.press(at: canvas.toView(from))
            canvas.drag(to: canvas.toView(to))
            canvas.release()
        }
        check(editor.veil.small == nil, "a capture just opened has no bare small picture yet")
        draw(.box, CGPoint(x: 400, y: 400), CGPoint(x: 1500, y: 1100))
        check(editor.shot.marks.count == 1, "and a mark need not wait for it")
        stands("a mark drawn before it is there")
        let ready = await until { editor.veil.small != nil }
        check(ready && canvas.halvesReady >= 4, "it comes after the smaller copies, a moment after the capture is opened")
        check(editor.veil.small?.frame == first.full && bytes(editor.veil.small?.image) == bytes(bare(first, editor.picture)?.image), "without the mark drawn meanwhile")
        draw(.arrow, CGPoint(x: 700, y: 2000), CGPoint(x: 2600, y: 1500))
        stands("a mark drawn once it is there")
        var quick = Double.infinity
        for _ in 0..<5 {
            let begin = CFAbsoluteTimeGetCurrent()
            _ = Render.thumb(editor.shot, picture: editor.picture, veil: editor.veil)
            quick = min(quick, (CFAbsoluteTimeGetCurrent() - begin) * 1000)
        }
        print(String(format: "     the list's picture of a whole screen is drawn again in %.2f ms", quick))
        check(quick < 10, "which takes no whole screen's shrinking")
        draw(.hide, CGPoint(x: 3000, y: 300), CGPoint(x: 4600, y: 1700))
        stands("a part hidden")
        editor.undo()
        stands("undone")
        editor.redo()
        stands("and done again")
        editor.tool = .crop
        editor.cropDraft = CGRect(x: 301, y: 207, width: 2503, height: 1999)
        editor.applyCrop()
        stands("cropped")
        editor.undo()
        stands("uncropped")
        editor.redo()

        // Another capture has its own, and a cropped one opened again has one of the part that is kept.
        let other = library.add(plain(3000, 2000, RGB(0x30D158)), mode: .screen, source: "Other", scale: 2)
        main.edit(other.id)
        let another = await until { canvas.editor?.veil.small != nil }
        check(another && canvas.editor?.shot.id == other.id && canvas.editor?.veil !== editor.veil && canvas.editor.map { same($0.shot, $0.picture, $0.veil) } == true, "another capture gets one of its own")
        library.veil(first.id)?.small = nil
        main.edit(first.id)
        let again = await until { canvas.editor?.veil.small != nil }
        check(again && canvas.editor?.shot.crop != nil && canvas.editor?.veil.small?.frame == canvas.editor?.shot.frame.integral, "a cropped capture opened again gets one of the part that is kept")
        check(canvas.editor.map { !$0.shot.marks.isEmpty && bytes($0.veil.small?.image) == bytes(bare($0.shot, $0.picture)?.image) } == true, "with none of the marks that are on it")
        // Gone over quickly, one capture's never ends up with another.
        for _ in 0..<6 {
            main.edit(other.id)
            main.edit(first.id)
        }
        main.edit(other.id)
        await wait(0.6)
        var mixed = 0
        for id in [first.id, other.id] {
            guard let shot = library.shot(id), let picture = library.picture(id), same(shot, picture, library.veil(id)) else { mixed += 1; continue }
        }
        check(mixed == 0, "and captures gone over quickly do not get each other's")
        // What is under a hidden part can be seen in it, so it is never written.
        library.flush()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []
        check(files.filter { $0.hasPrefix(first.id) }.allSatisfy { $0 == "\(first.id).png" || $0 == "\(first.id).small.png" }, "it is in no file")
        library.remove(other.id)
        library.remove(first.id)
        main.root.layoutSubtreeIfNeeded()
    }

    private static func nothingAsked() {
        check(Permission.requests == 2, "macOS was asked about the screen only by its two buttons, which in a scratch home ask nothing")
        check(FolderAccess.requests == 1, "and about a folder only by its button, which in a scratch home asks nothing either")
        check(LoginItem.requests == 0, "the login items were never touched")
        check(Hotkeys.held == 0, "no key was taken from the Mac")
        check(Clipboard.board.name != NSPasteboard.general.name, "the Mac's clipboard was never written")
        check(NSApp.windows.filter(\.isVisible).allSatisfy { $0.frame.origin.x < -10_000 }, "no window is on a screen")
        check((Screens.source as? MadeUpScreen) != nil, "every picture came from the made-up screen")
        check(StatusItemController.shared.item == nil, "nothing was put in the menu bar")
    }
}

/// A window that says it can be seen and has no number the window server would know, as the menu bar
/// item's window does on a Mac whose menu bar has no room for it.
private final class NumberlessWindow: NSWindow {
    private let number: Int
    init(_ number: Int) {
        self.number = number
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }
    override var windowNumber: Int { number }
    /// Off once the check is over: the window was never on a screen.
    var pretends = true
    override var isVisible: Bool { pretends }
}
