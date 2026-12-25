import AppKit
import Carbon.HIToolbox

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

    /// Saves a capture by hand and waits for the file.
    private static func save(_ id: String, format: FileFormat? = nil, to folder: URL? = nil) -> Result<URL, Exporter.Failure> {
        var answer = Result<URL, Exporter.Failure>.failure(.write("No answer came."))
        Exporter.save(id, format: format, to: folder) { answer = $0 }
        Library.shared.settle()
        return answer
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
        check(!Preferences.shared.welcomed && AppDelegate.firstPane == .welcome, "a new home has not been welcomed yet: the window opens on the welcome page")
        shortcuts()
        geometry()
        madeUpScreen()
        await captures()
        history()
        await handingOut()
        marks()
        files()
        editorModel()
        canvas()
        await closer()
        pins()
        await card()
        windowAndSettings()
        welcome()
        await about()
        savingByHand()
        await FolderSelfTest.run()
        await NextCaptureSelfTest.run()
        await permission()
        timing()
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
        check(await until { announced.count == 1 } && source.grabs == 1, "one picture was taken for it")
        Capturer.settle()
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
        Capturer.settle()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Preferences.shared.saveFolder.path)) ?? []
        check(saved != nil && files.count == 1 && files[0].hasPrefix("Dotsnap ") && files[0].hasSuffix(".png"), "with saving on, a capture is written into the folder under a dated name")
        Preferences.shared.savesAfterCapture = false
        Preferences.shared.copiesAfterCapture = false
        Clipboard.board.clearContents()
        _ = await Capturer.run(.screen)
        Capturer.settle()
        check(Clipboard.board.data(forType: .png) == nil, "with copying off, the clipboard is left alone")
        Preferences.shared.copiesAfterCapture = true
        Preferences.shared.showsCard = false
        CardController.shared.dismiss()
        _ = await Capturer.run(.screen)
        await until { announced.count == library.shots.count }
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

    private static func history() {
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
        check(library.bytes > 0, "it knows how much room they take")
        Preferences.shared.historyLimit = 50

        library.clear()
        library.flush()
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []).filter { $0.hasSuffix(".png") }
        check(library.shots.isEmpty && library.selected == nil && left.isEmpty, "clearing the history leaves nothing behind")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Preferences.shared.saveFolder.path)) ?? []
        check(files.count == 1, "but a file that was saved stays where it is")
    }

    // MARK: From a capture to the clipboard and the files

    private static func handingOut() async {
        let library = Library.shared, preferences = Preferences.shared, board = Clipboard.board
        let files = FileManager.default
        guard let made = Screens.source as? MadeUpScreen else { return }
        let source = HandedScreen()
        Screens.source = source
        CardController.shared.dismiss()
        let normally = library.writeFile
        defer {
            Screens.source = made
            library.writeFile = normally
            preferences.savesAfterCapture = false
            preferences.format = .png
        }
        func file(_ shot: Shot?) -> URL { library.folder.appendingPathComponent("\(shot?.id ?? "none").png") }
        func saved() -> [URL] { ((try? files.contentsOfDirectory(at: preferences.saveFolder, includingPropertiesForKeys: nil)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") } }
        func emptySaved() { saved().forEach { try? files.removeItem(at: $0) } }
        func packed(_ picture: CGImage) -> Data? { PictureFile.data(picture, format: .png, scale: 2) }
        /// Holds up everything that is packed or saved until it is let go.
        func hold() -> () -> Void {
            let gate = DispatchSemaphore(value: 0)
            library.inBackground { gate.wait() }
            return { gate.signal() }
        }
        /// Lets go in a moment, while the main thread waits.
        func releaseSoon(_ release: @escaping () -> Void) {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { release() }
        }
        func capture(_ picture: CGImage) async -> Shot? {
            source.picture = picture
            return await Capturer.run(.screen)
        }
        let kept = saved()
        let elsewhere = App.home.appendingPathComponent("Put aside", isDirectory: true)
        try? files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for one in kept { try? files.moveItem(at: one, to: elsewhere.appendingPathComponent(one.lastPathComponent)) }

        // The same bytes as ever, in all three places.
        preferences.savesAfterCapture = true
        let first = HandedScreen.picture(1)
        board.clearContents()
        board.setString("before", forType: .string)
        var release = hold()
        let shot = await capture(first)
        check(board.string(forType: .string) == nil && board.data(forType: .png) == nil, "from the moment a capture is taken, what was on the clipboard before cannot be pasted in its place")
        check(shot != nil && !files.fileExists(atPath: file(shot).path) && saved().isEmpty, "a capture is taken before its picture is packed: nothing waits for that")
        check(shot.flatMap { library.picture($0.id) } === first, "and it can be looked at meanwhile")
        release()
        Capturer.settle()
        let rep = NSBitmapImageRep(cgImage: first)
        rep.size = CGSize(width: first.width / 2, height: first.height / 2)
        check(board.pasteboardItems?.count == 1 && board.pasteboardItems?.first?.types == [.png, .tiff], "then the clipboard has it as PNG and TIFF, in that order")
        check(board.data(forType: .png) == packed(first) && board.data(forType: .tiff) == rep.tiffRepresentation, "each with the bytes copying a picture by hand would give")
        check((try? Data(contentsOf: file(shot))) == packed(first), "the history's file has the same bytes as the clipboard")
        check(shot.map { Render.image($0, picture: first) }?.flatMap(packed) == (try? Data(contentsOf: saved().first ?? file(nil))), "and the saved file those of the capture drawn and saved by hand")
        emptySaved()
        let shadowed = Trim.shadowed(first, scale: 2) ?? first
        let window = await capture(shadowed)
        Capturer.settle()
        let drawn = window.flatMap { Render.image($0, picture: shadowed) }.flatMap(packed)
        check(drawn != nil && drawn == (try? Data(contentsOf: saved().first ?? file(nil))) && packed(shadowed) == (try? Data(contentsOf: file(window))), "so it is for a window with its shadow")
        emptySaved()
        preferences.format = .jpeg
        let photo = await capture(first)
        Capturer.settle()
        check(saved().first?.pathExtension == "jpg" && photo.flatMap { Render.image($0, picture: first) }.flatMap { PictureFile.data($0, format: .jpeg, scale: 2) } == (try? Data(contentsOf: saved().first ?? file(nil))), "a capture is saved by itself as JPEG when that is chosen")
        preferences.format = .png
        emptySaved()

        // Whose turn it is on the clipboard.
        release = hold()
        _ = await capture(HandedScreen.picture(2))
        board.clearContents()
        board.setString("theirs", forType: .string)
        release()
        Capturer.settle()
        check(board.string(forType: .string) == "theirs" && board.data(forType: .png) == nil, "what is copied after a capture was taken is not replaced by it")
        release = hold()
        let older = HandedScreen.picture(3), newer = HandedScreen.picture(4)
        _ = await capture(older)
        releaseSoon(release)
        _ = await capture(newer)
        check(library.shots.dropFirst().first.map { files.fileExists(atPath: file($0).path) } == true && board.data(forType: .png) == nil, "a second capture waits until the first is handed out")
        Capturer.settle()
        check(board.data(forType: .png) == packed(newer), "of two captures in quick succession the newer one ends up on the clipboard")
        release = hold()
        _ = await capture(older)
        board.clearContents()
        board.setString("between", forType: .string)
        releaseSoon(release)
        _ = await capture(newer)
        Capturer.settle()
        check(board.data(forType: .png) == packed(newer), "also when something was copied between them")
        emptySaved()

        // Hidden before it was packed: it is handed out as it was taken first, and the hidden part goes nowhere after.
        for cropped in [false, true] {
            board.clearContents()
            release = hold()
            guard var marked = await capture(first) else { check(false, "a capture can be taken"); return }
            if cropped {
                marked.crop = CGRect(x: 20, y: 20, width: 100, height: 60)
            } else {
                marked.marks = [Mark(kind: .hide, a: CGPoint(x: 40, y: 40), b: CGPoint(x: 200, y: 140))]
            }
            releaseSoon(release)
            library.update(marked)
            let changes = board.changeCount, names = saved()
            check(library.underway == nil && board.data(forType: .png) == packed(first) && names.count == 1, "a capture is on the clipboard and in the folder as it was taken before it is \(cropped ? "cropped" : "marked")")
            Capturer.settle()
            check(board.changeCount == changes && saved() == names, "and nothing of it is handed out after that")
            Clipboard.copy(marked.id)
            let wanted = Render.image(marked, picture: first).flatMap(packed)
            check(wanted != nil && wanted != packed(first) && board.data(forType: .png) == wanted, "but for how it is now, when that is copied")
            check(library.thumb(marked.id)?.bytes() == Render.thumb(marked, picture: first)?.bytes(), "and its small copy shows it so")
            emptySaved()
        }

        // Marked while the queue is busy: the file of the old small copy is still there, and must not be read back.
        library.settle()
        if var marked = await capture(first) {
            Capturer.settle()
            library.flush()
            release = hold()
            marked.marks = [Mark(kind: .hide, a: CGPoint(x: 40, y: 40), b: CGPoint(x: 200, y: 140))]
            library.update(marked)
            let small = library.folder.appendingPathComponent("\(marked.id).small.png")
            check(files.fileExists(atPath: small.path) && library.thumb(marked.id)?.bytes() == Render.thumb(marked, picture: first)?.bytes(), "a small copy from before a part was hidden is not shown again, though its file is still there")
            release()
            library.flush()
            check(PictureFile.read(small)?.bytes() == Render.thumb(marked, picture: first)?.bytes(), "and the file is the new one a moment later")
        }
        emptySaved()

        // Deleted before it was packed.
        release = hold()
        let brief = await capture(older)
        if let brief { library.remove(brief.id) }
        release()
        Capturer.settle()
        check(!files.fileExists(atPath: file(brief).path) && library.waiting == 0, "a capture deleted before it was packed leaves no file in the history")
        check(board.data(forType: .png) == packed(older) && saved().count == 1, "but it was taken: it is copied and saved like any other")
        check(brief.map { library.thumb($0.id) == nil && !files.fileExists(atPath: library.folder.appendingPathComponent("\($0.id).small.png").path) } == true, "and no small copy of it is kept")
        emptySaved()

        // Saved by itself and by hand at the same moment: the first one asked for has the first name.
        release = hold()
        let twice = await capture(newer)
        var byHand: Result<URL, Exporter.Failure>?
        if let twice { Exporter.save(twice.id) { byHand = $0 } }
        check(byHand == nil && saved().isEmpty, "saving by hand does not wait for a capture that is still to be saved by itself")
        release()
        Capturer.settle()
        let plainName = twice.map { ShotWords.fileName($0.date) } ?? ""
        check(Set(saved().map(\.lastPathComponent)) == ["\(plainName).png", "\(plainName) 2.png"], "a capture saved by itself and by hand at once is there twice")
        if case .success(let file)? = byHand { check(file.lastPathComponent == "\(plainName) 2.png", "and the one saved by hand has the 2") } else { check(false, "and the one saved by hand has the 2") }
        emptySaved()

        // A save that goes wrong is said so, later.
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: preferences.saveFolder.path)
        let refused = await capture(older)
        Capturer.settle()
        check(refused != nil && Capturer.lastError?.hasPrefix("The file could not be written") == true, "a capture that cannot be saved says why")
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: preferences.saveFolder.path)
        _ = await capture(older)
        Capturer.settle()
        check(Capturer.lastError == nil && saved().count == 1, "and the next one that can be says nothing")
        emptySaved()

        // A disk that is slow, and one that is full: no capture is lost.
        preferences.savesAfterCapture = false
        library.writeFile = { data, file in
            usleep(30_000)
            try normally(data, file)
        }
        func burst(_ count: Int) async -> [(Shot, CGImage)] {
            var taken: [(Shot, CGImage)] = []
            for number in 0..<count {
                let picture = HandedScreen.picture(100 + number)
                if let shot = await capture(picture) { taken.append((shot, picture)) }
            }
            return taken
        }
        func allThere(_ taken: [(Shot, CGImage)]) -> Bool {
            taken.allSatisfy { shot, picture in library.picture(shot.id)?.bytes() == picture.bytes() }
        }
        let slow = await burst(12)
        check(slow.count == 12 && allThere(slow), "with a slow disk every one of twelve quick captures can be opened at once")
        Capturer.settle()
        check(library.waiting == 0 && slow.allSatisfy { (try? Data(contentsOf: file($0.0))) == packed($0.1) }, "and is a file in the end, and held no longer")
        library.writeFile = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let full = await burst(7)
        Capturer.settle()
        check(library.waiting == 7 && full.allSatisfy { !files.fileExists(atPath: file($0.0).path) } && allThere(full), "with a full disk every capture is held on to and can be opened")
        library.remove(full[0].0.id)
        check(library.waiting == 6, "but for one that is deleted")
        library.writeFile = normally
        let next = await burst(1)
        Capturer.settle()
        check(library.waiting == 0 && (full.dropFirst() + next).allSatisfy { (try? Data(contentsOf: file($0.0))) == packed($0.1) }, "once there is room again the next capture has them all written")
        check(!files.fileExists(atPath: file(full[0].0).path), "and the deleted one stays gone")

        // Quitting right after a capture, with one that could not be written before.
        library.writeFile = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let stuck = await burst(1)
        Capturer.settle()
        library.writeFile = normally
        preferences.savesAfterCapture = true
        let final = await capture(newer)
        AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        check(board.data(forType: .png) == packed(newer) && (try? Data(contentsOf: file(final))) == packed(newer) && saved().count == 1, "an app that quits right after a capture leaves it on the clipboard, in the history and in the folder")
        check((try? Data(contentsOf: file(stuck[0].0))) == packed(stuck[0].1), "and writes what it could not write before")
        let index = (try? Data(contentsOf: library.folder.appendingPathComponent("captures.json"))).flatMap { try? JSONDecoder().decode([Shot].self, from: $0) }
        check(index == library.shots, "and the list of them")
        emptySaved()

        await anyOrder(source, emptySaved: emptySaved, saved: saved)

        // Whoever shows the captures is told once of each.
        var told = 0
        let watcher = NotificationCenter.default.addObserver(forName: Library.changed, object: nil, queue: nil) { _ in told += 1 }
        library.add(older, mode: .area, source: "Test", scale: 2)
        check(told == 1, "a new capture is announced once")
        preferences.historyLimit = 20
        for _ in 0..<21 { library.add(plain(40, 30), mode: .area, source: "Test", scale: 2) }
        told = 0
        library.selected = library.shots.last?.id
        library.add(plain(40, 30), mode: .area, source: "Test", scale: 2)
        check(told == 2 && library.selected == library.shots.first?.id, "also when it takes the place of the one that was chosen")
        NotificationCenter.default.removeObserver(watcher)
        preferences.historyLimit = 50
        library.clear()
        Capturer.settle()
        check(library.waiting == 0 && ((try? files.contentsOfDirectory(atPath: library.folder.path)) ?? []).filter { $0.hasSuffix(".png") }.isEmpty, "and clearing the history right after leaves nothing in it")
        for one in kept { try? files.moveItem(at: elsewhere.appendingPathComponent(one.lastPathComponent), to: one) }
        CardController.shared.dismiss()
    }

    /// Everything that can happen around a capture, in an order drawn from fixed seeds, next to a plain account of
    /// what has to come of it. The clipboard is looked at after every step, the files at the end of every run.
    private static func anyOrder(_ source: HandedScreen, emptySaved: () -> Void, saved: () -> [URL]) async {
        struct Seeded: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        enum Held: Equatable {
            case words(String), picture(Data, of: String?)
        }
        let library = Library.shared, preferences = Preferences.shared, board = Clipboard.board
        let normally = library.writeFile, plainly = Exporter.writeFile
        let (limit, copies) = (preferences.historyLimit, preferences.copiesAfterCapture)
        /// How long the folder takes for a file, for the queue that writes there to read.
        let lag = DispatchQueue(label: "lag")
        nonisolated(unsafe) var folderLag: UInt32 = 0
        Exporter.writeFile = { data, file in
            usleep(lag.sync { folderLag })
            try plainly(data, file)
        }
        preferences.historyLimit = 6
        defer {
            library.writeFile = normally
            library.settle()
            Exporter.writeFile = plainly
            preferences.historyLimit = limit
            preferences.copiesAfterCapture = copies
        }
        var wrong: [String] = []
        var steps = 0, taken = 0, early = 0, marked = 0
        for seed in 1...60 as ClosedRange<UInt64> {
            var chance = Seeded(state: seed)
            Capturer.settle()
            library.clear()
            library.flush()
            emptySaved()
            var shots: [(shot: Shot, picture: CGImage)] = []
            var files: [String: Data] = [:]
            var held = Held.words("start \(seed)")
            var asked = 0, answered = 0
            func fail(_ what: String) { wrong.append("seed \(seed), step \(steps): \(what)") }
            func packed(_ image: CGImage?, _ format: FileFormat = .png) -> Data? { image.flatMap { PictureFile.data($0, format: format, scale: 2) } }
            /// What the folder has to hold: names go to whoever asks first.
            func note(_ shot: Shot, _ picture: CGImage) {
                let base = ShotWords.fileName(shot.date), ext = preferences.format.ext
                var name = "\(base).\(ext)", number = 2
                while files[name] != nil { name = "\(base) \(number).\(ext)"; number += 1 }
                files[name] = packed(Render.image(shot, picture: picture), preferences.format)
            }
            func others(_ words: String) {
                board.clearContents()
                board.setString(words, forType: .string)
                held = .words(words)
            }
            func holds() -> Bool {
                switch held {
                case .words(let words): return board.string(forType: .string) == words && board.data(forType: .png) == nil
                case .picture(let data, _): return board.data(forType: .png) == data
                }
            }
            others("start \(seed)")
            for _ in 0..<50 {
                steps += 1
                let at = shots.isEmpty ? nil : Int.random(in: 0..<min(shots.count, 3), using: &chance)
                switch Int.random(in: 0..<20, using: &chance) {
                case 0..<7:
                    taken += 1
                    let picture = HandedScreen.picture(1000 + taken, width: 120, height: 80)
                    source.picture = picture
                    guard let shot = await Capturer.run(.screen) else { fail("no capture"); continue }
                    shots.insert((shot, picture), at: 0)
                    if shots.count > 6 { shots.removeLast() }
                    if preferences.copiesAfterCapture { held = .picture(packed(picture) ?? Data(), of: shot.id) }
                    if preferences.savesAfterCapture { note(shot, picture) }
                case 7, 8:
                    guard let at else { continue }
                    marked += 1
                    var shot = shots[at].shot
                    if Bool.random(using: &chance) {
                        let x = Double(Int.random(in: 0..<60, using: &chance))
                        shot.marks.append(Mark(kind: .hide, a: CGPoint(x: x, y: 5), b: CGPoint(x: x + 30, y: 50)))
                    } else {
                        shot.crop = CGRect(x: Int.random(in: 0..<40, using: &chance), y: 4, width: 50, height: 40)
                    }
                    library.update(shot)
                    shots[at].shot = shot
                    // From here on the picture as it was taken goes nowhere: it has to be where it was going.
                    if library.underway != nil { fail("marked while it was handed out") }
                    if case .picture(_, shot.id) = held, !holds() { fail("marked before it was on the clipboard") }
                case 9:
                    guard let at else { continue }
                    library.remove(shots.remove(at: at).shot.id)
                case 10, 11: others("words \(steps)")
                case 12:
                    guard let at else { continue }
                    let (shot, picture) = shots[at]
                    if !Clipboard.copy(shot.id) { fail("not copied") }
                    held = .picture(packed(Render.image(shot, picture: picture)) ?? Data(), of: nil)
                case 13:
                    guard let at else { continue }
                    asked += 1
                    Exporter.save(shots[at].shot.id) { result in
                        answered += 1
                        if case .failure = result { fail("not saved") }
                    }
                    note(shots[at].shot, shots[at].picture)
                case 14:
                    preferences.copiesAfterCapture = Int.random(in: 0..<4, using: &chance) > 0
                    preferences.savesAfterCapture = Bool.random(using: &chance)
                    source.pause = Int.random(in: 0..<4, using: &chance)
                    preferences.format = Int.random(in: 0..<4, using: &chance) == 0 ? .jpeg : .png
                case 15:
                    let slow = UInt32.random(in: 0..<6000, using: &chance), full = Int.random(in: 0..<3, using: &chance) == 0
                    library.writeFile = { data, file in
                        usleep(slow)
                        if full { throw CocoaError(.fileWriteOutOfSpace) }
                        try normally(data, file)
                    }
                case 16:
                    let slow = UInt32.random(in: 0..<8000, using: &chance)
                    if Bool.random(using: &chance) { library.inBackground { usleep(slow) } } else { lag.sync { folderLag = slow } }
                case 17, 18: try? await Task.sleep(for: .milliseconds(Int.random(in: 0..<8, using: &chance)))
                default:
                    guard Int.random(in: 0..<3, using: &chance) == 0 else { continue }
                    AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
                    if library.underway != nil || !holds() { fail("quit before everything was handed out") }
                }
                // The right thing, or nothing at all while it is on its way.
                if !holds() {
                    early += 1
                    guard case .picture(_, let id?) = held, library.underway == id, board.pasteboardItems?.isEmpty != false else {
                        fail("the wrong thing on the clipboard")
                        continue
                    }
                }
                if !shots.allSatisfy({ library.picture($0.shot.id)?.bytes() == $0.picture.bytes() }) { fail("a capture that cannot be opened") }
            }
            library.writeFile = normally
            AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            if !holds() { fail("the wrong thing on the clipboard in the end") }
            if library.waiting != 0 || library.underway != nil || asked != answered { fail("something still on its way in the end") }
            let there = Dictionary(uniqueKeysWithValues: saved().map { ($0.lastPathComponent, (try? Data(contentsOf: $0)) ?? Data()) })
            if there != files { fail("\(there.count) saved files and not the \(files.count) there should be") }
            let index = (try? Data(contentsOf: library.folder.appendingPathComponent("captures.json"))).flatMap { try? JSONDecoder().decode([Shot].self, from: $0) }
            if index != shots.map(\.shot) || library.shots != index { fail("another list of captures") }
            for (shot, picture) in shots {
                if (try? Data(contentsOf: library.folder.appendingPathComponent("\(shot.id).png"))) != packed(picture) { fail("a capture that is not on disk") }
                if library.thumb(shot.id)?.bytes() != Render.thumb(shot, picture: picture)?.bytes() { fail("a small copy of something else") }
            }
            library.flush()
            let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []).filter { $0.hasSuffix(".png") })
            if names != Set(shots.flatMap { ["\($0.shot.id).png", "\($0.shot.id).small.png"] }) { fail("a file of a capture that is gone") }
        }
        source.pause = 0
        wrong.prefix(5).forEach { print("      \($0)") }
        check(wrong.isEmpty, "\(steps) steps in sixty orders, \(taken) captures among them: none lost, none stale, none out of turn, each file and name as it has to be")
        check(early > 20 && marked > 100, "and the clipboard was looked at while a capture was on its way")
        preferences.format = .png
        preferences.savesAfterCapture = false
        library.clear()
        emptySaved()
    }

    // MARK: Saving by hand

    /// Save, pressed anywhere: the file is made away from the main thread, holds the capture as it was at that
    /// moment whatever comes after, and is spoken of once it is there.
    private static func savingByHand() {
        let library = Library.shared, preferences = Preferences.shared, files = FileManager.default
        let main = MainWindow.shared, pane = main.root.editor, corner = CardController.shared
        let folder = preferences.saveFolder, aside = App.home.appendingPathComponent("Put away", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.moveItem(at: folder, to: aside)
        let normally = Exporter.writeFile, limit = preferences.historyLimit
        defer {
            Exporter.writeFile = normally
            preferences.historyLimit = limit
            library.clear()
            library.settle()
            corner.dismiss()
            main.close()
            try? files.removeItem(at: folder)
            try? files.moveItem(at: aside, to: folder)
        }
        /// Everything in the folder, a file that is only there for a while or out of sight included.
        func names() -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func bytes(_ name: String?) -> Data? { name.flatMap { try? Data(contentsOf: folder.appendingPathComponent($0)) } }
        func empty() { try? files.removeItem(at: folder) }
        /// Holds up everything that is packed or saved until it is let go.
        func hold() -> () -> Void {
            let gate = DispatchSemaphore(value: 0)
            library.inBackground { gate.wait() }
            return { gate.signal() }
        }
        let hidden = Mark(kind: .hide, a: CGPoint(x: 40, y: 40), b: CGPoint(x: 200, y: 140))
        let picture = HandedScreen.picture(7000)
        func take(_ marks: [Mark], crop: CGRect? = nil) -> Shot {
            var shot = library.add(picture, mode: .area, source: "Test", scale: 2)
            shot.marks = marks
            shot.crop = crop
            library.update(shot)
            library.settle()
            return shot
        }
        /// The bytes the file had when it was made on the spot, from what the library draws for a copy or a pin.
        func onTheSpot(_ shot: Shot, _ format: FileFormat = .png) -> Data? { library.rendered(shot.id).flatMap { PictureFile.data($0, format: format, scale: shot.scale) } }
        func open(_ shot: Shot) {
            main.edit(shot.id)
            pane.say("NOTHING YET")
        }
        func canReveal() -> Bool { pane.moreItems().first { $0.title == "Show Saved File in Finder" }?.isEnabled == true }
        var said: String { pane.status.display.text }

        // Nothing is said, and nothing is there, before the file is.
        var every: [Mark] = Mark.Kind.allCases.enumerated().map { index, kind in
            var mark = Mark(kind: kind, a: CGPoint(x: 30 + index * 40, y: 30 + index * 20), b: CGPoint(x: 130 + index * 40, y: 100 + index * 20), ink: Ink.allCases[index], weight: index % 3 + 1)
            mark.text = "Look here\nand here"
            mark.number = 12
            return mark
        }
        var blurred = hidden
        blurred.style = .blur
        every.append(blurred)
        for format in FileFormat.allCases {
            let shot = take(every, crop: CGRect(x: 10, y: 10, width: 440, height: 290))
            open(shot)
            let release = hold()
            pane.savePicture(format)
            check(names().isEmpty && said == "NOTHING YET" && pane.lastSaved == nil && !canReveal(), "Save as \(format.title) holds nothing up, and says nothing while there is no file to show")
            release()
            library.settle()
            check(said == "SAVED" && names() == ["\(ShotWords.fileName(shot.date)).\(format.ext)"] && pane.lastSaved?.lastPathComponent == names().first && canReveal(), "once the file is there it says so, and can show it")
            check(onTheSpot(shot, format) != nil && bytes(names().first) == onTheSpot(shot, format), "it has the bytes it would have, made on the spot, with every kind of mark")
            empty()
        }

        // The same bytes also while the main thread draws the same marks.
        let busy = take(every)
        open(busy)
        let calm = onTheSpot(busy)
        var steady = true
        for _ in 0..<20 {
            pane.savePicture(.png)
            for _ in 0..<4 { steady = steady && Render.image(busy, picture: picture).flatMap { PictureFile.data($0, format: .png, scale: 2) } == calm }
        }
        library.settle()
        check(steady && names().count == 20 && names().allSatisfy { bytes($0) == calm }, "twenty files written while the window draws the same capture are all the same")
        empty()

        // Whatever is done to the capture right after, the file is of the moment Save was pressed.
        let after: [(String, (Shot) -> Void)] = [
            ("marked", { shot in
                guard let editor = pane.editor else { return }
                editor.add(blurred)
                editor.commit()
            }),
            ("cropped", { shot in
                var cropped = shot
                cropped.crop = CGRect(x: 5, y: 5, width: 60, height: 40)
                library.update(cropped)
            }),
            ("undone", { _ in pane.editor?.undo() }),
            ("without its marks", { _ in pane.editor?.clearMarks() }),
            ("deleted", { shot in library.remove(shot.id) }),
            ("gone with the whole history", { _ in library.clear() }),
            ("too old for the history", { _ in
                preferences.historyLimit = 1
                library.add(HandedScreen.picture(7002), mode: .area, source: "Test", scale: 2)
                preferences.historyLimit = limit
            }),
        ]
        for (what, change) in after {
            let shot = take([])
            open(shot)
            pane.editor?.add(hidden)
            pane.editor?.commit()
            let wanted = onTheSpot(library.shot(shot.id) ?? shot)
            let release = hold()
            pane.savePicture(nil)
            change(shot)
            check(library.shot(shot.id)?.marks != [hidden] || library.shot(shot.id)?.crop != nil, "a capture is \(what) right after Save, which waits for nothing")
            release()
            library.settle()
            check(wanted != nil && names().count == 1 && bytes(names().first) == wanted, "and the file is as it was when Save was pressed")
            empty()
        }

        // One that is not in memory any more is read from the history's file, which may be gone a moment later.
        let old = take([hidden])
        let oldBytes = onTheSpot(old)
        for number in 0..<6 { library.add(HandedScreen.picture(7010 + number), mode: .area, source: "Test", scale: 2) }
        library.settle()
        var release = hold()
        (main.root.sidebar.menu(for: old.id).items.first { $0.title == "Save" } as? ActionItem)?.fire()
        library.clear()
        release()
        library.settle()
        check(oldBytes != nil && names().count == 1 && bytes(names().first) == oldBytes && !files.fileExists(atPath: library.folder.appendingPathComponent("\(old.id).png").path), "Save in the list writes a capture that was not open, though its history is cleared right after")
        empty()

        // What is hidden is nowhere in what is written, and nothing else is written.
        let secret = take([hidden])
        open(secret)
        var seen: [Data] = [], besides: [String] = []
        Exporter.writeFile = { data, file in
            seen.append(data)
            besides += (try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []
            try normally(data, file)
        }
        pane.savePicture(nil)
        library.settle()
        Exporter.writeFile = normally
        let shown = Pixels(names().first.flatMap { PictureFile.read(folder.appendingPathComponent($0)) }), under = Pixels(picture)
        let same = (45..<195).reduce(0) { $0 + (shown?[$1, 90] == under?[$1, 90] ? 1 : 0) }
        check(seen == [onTheSpot(secret)] && besides.isEmpty && names().count == 1, "one file is written, once, and nothing beside it on the way")
        check(shown != nil && same < 15, "and what was hidden is not in it")
        empty()

        // Two at once: in order, each under its own name.
        let twice = take([hidden])
        open(twice)
        release = hold()
        pane.savePicture(.png)
        pane.savePicture(.jpeg)
        pane.savePicture(.png)
        release()
        library.settle()
        let base = ShotWords.fileName(twice.date)
        check(names() == ["\(base) 2.png", "\(base).jpg", "\(base).png"] && bytes("\(base).png") == bytes("\(base) 2.png"), "Save pressed three times at once gives three files, none over another")
        check(pane.lastSaved?.lastPathComponent == "\(base) 2.png", "and the last one is the one to show")
        empty()

        // Another capture is open by the time the file is there.
        let another = take([])
        open(twice)
        release = hold()
        pane.savePicture(nil)
        open(another)
        release()
        library.settle()
        check(names() == ["\(base).png"] && said == "NOTHING YET" && pane.lastSaved == nil && !canReveal(), "a capture opened meanwhile is not said to be saved, nor is the other one's file shown for it")
        open(twice)
        release = hold()
        pane.savePicture(nil)
        open(another)
        open(twice)
        release()
        library.settle()
        check(said == "SAVED" && pane.lastSaved?.lastPathComponent == "\(base) 2.png", "but back on the first one, it is")
        empty()

        // The app quits, or its window closes, right after Save, with a slow folder.
        Exporter.writeFile = { data, file in
            usleep(80_000)
            try normally(data, file)
        }
        open(twice)
        pane.savePicture(nil)
        pane.savePicture(.jpeg)
        check(names().isEmpty, "a slow folder holds nothing up")
        main.close()
        AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        check(names() == ["\(base).jpg", "\(base).png"] && bytes("\(base).png") == onTheSpot(twice), "an app that quits right after Save has written the files first")
        Exporter.writeFile = normally
        empty()

        // What goes wrong is told, in the same words, wherever the user is by then.
        func fails(_ what: String, _ words: String, _ prepare: () -> Void, _ undo: () -> Void) {
            for moved in [false, true] {
                Exporter.reported = nil
                open(another)
                open(twice)
                let release = hold()
                pane.savePicture(nil)
                if moved { open(another) }
                prepare()
                release()
                library.settle()
                undo()
                check(Exporter.reported?.hasPrefix(words) == true && said == (moved ? "NOTHING YET" : "NOT SAVED") && pane.lastSaved == nil, "\(what) is told\(moved ? " with another capture open too, and not as if it were about that one" : ""): \(words)")
            }
            check(!names().contains { $0.hasPrefix("Dotsnap") }, "and leaves no part of a file")
        }
        fails("a full disk", "The file could not be written", { Exporter.writeFile = { _, _ in throw CocoaError(.fileWriteOutOfSpace) } }, { Exporter.writeFile = normally })
        fails("a folder that cannot be made", "The folder \(folder.path) cannot be written to", { empty(); try? Data().write(to: folder) }, { empty() })
        fails("a folder that takes no files", "The file could not be written", {
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        }, { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) })
        fails("a folder taken away while the file was packed", "The file could not be written", {
            Exporter.writeFile = { data, file in
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                try normally(data, file)
            }
        }, { Exporter.writeFile = normally })
        Exporter.reported = nil
        open(twice)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        release = hold()
        pane.savePicture(nil)
        empty()
        release()
        library.settle()
        check(names() == ["\(base).png"] && said == "SAVED" && Exporter.reported == nil, "a folder taken away before that is made again")
        empty()

        // The card in the corner, and a pin.
        corner.show(twice)
        corner.view?.setHovering(true)
        var view = corner.view
        release = hold()
        view?.save.action?()
        check(view?.said == "" && view?.save.isHidden == true && names().isEmpty, "Save on the card says nothing yet either, and cannot be pressed twice")
        release()
        library.settle()
        check(view?.said == "SAVED" && names() == ["\(base).png"], "until the file is there")
        empty()
        Exporter.writeFile = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        corner.show(twice)
        view = corner.view
        view?.save.action?()
        library.settle()
        check(view?.said == "NOT SAVED" && Exporter.reported == nil, "the card says so itself when it goes wrong")
        corner.show(twice)
        corner.view?.save.action?()
        corner.show(another)
        library.settle()
        check(corner.view?.said == "" && Exporter.reported?.hasPrefix("The file could not be written") == true, "and once it is gone it is told all the same, and not on the next card")
        Exporter.reported = nil
        corner.show(twice)
        corner.view?.save.action?()
        AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        check(Exporter.reported != nil, "also when the app quits")
        Exporter.writeFile = normally
        if let pin = PinController.shared.pin(twice.id) {
            (PinController.shared.menu(for: pin).items.first { $0.title == "Save" } as? ActionItem)?.fire()
            PinController.shared.closeAll()
            library.settle()
            check(bytes("\(base).png") == onTheSpot(twice), "Save on a pin writes the same file, though the pin is closed right after")
        }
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
        guard case .success(let first) = save(shot.id, to: target) else { check(false, "a capture can be saved"); return }
        check(first.lastPathComponent == "Dotsnap 2026-12-06 at 14.03.22.png" && PictureFile.read(first)?.width == clear.width, "a capture is saved whole, in a folder that is made if need be")
        guard case .success(let again) = save(shot.id, format: .jpeg, to: target) else { check(false, "a capture can be saved as JPEG"); return }
        guard case .success(let third) = save(shot.id, to: target) else { check(false, "a capture can be saved twice"); return }
        check(again.pathExtension == "jpg" && third.lastPathComponent.hasSuffix("at 14.03.22 2.png"), "saved again it never writes over the first")
        let blocked = folder.appendingPathComponent("b.png").appendingPathComponent("inside")
        if case .failure(.folder) = save(shot.id, to: blocked) { check(true, "a folder that cannot be made is said so") } else { check(false, "a folder that cannot be made is said so") }
        if case .failure(.nothing) = save("no-such-capture") { check(true, "a capture that is gone cannot be saved") } else { check(false, "a capture that is gone cannot be saved") }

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
        library.settle()
        check(pane.lastSaved.flatMap { PictureFile.read($0) }.map { $0.width == 600 && $0.height == 500 } == true && pane.status.display.text == "SAVED", "Save writes the same picture")
        pane.savePicture(.jpeg)
        library.settle()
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
        await until { corner.isShowing }
        Capturer.settle()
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
        library.settle()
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
        check(await until { corner.view?.id == next?.id }, "the next capture takes the card's place")
        corner.view?.onOpen()
        check(!corner.isShowing && MainWindow.shared.isOpen && library.selected == next?.id && MainWindow.shared.root.pane == .capture, "a click on it opens the capture to draw on")
        _ = await Capturer.run(.screen)
        Capturer.settle()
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
        await until { CardController.shared.isShowing }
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

/// A screen that hands over whatever picture it is given, the way macOS does: in the display's own colours.
@MainActor
private final class HandedScreen: ScreenSource {
    var picture = HandedScreen.picture(0)

    func screens() -> [ScreenInfo] { [ScreenInfo(id: 1, name: "Test", frame: CGRect(x: 0, y: 0, width: 240, height: 160), scale: 2)] }
    func windows() -> [WindowInfo] { [] }
    func pointer() -> CGPoint { .zero }
    /// How long taking a picture takes, in milliseconds.
    var pause = 0
    func grab(_ screen: ScreenInfo) async throws -> CGImage {
        if pause > 0 { try? await Task.sleep(for: .milliseconds(pause)) }
        return picture
    }
    func grab(_ window: WindowInfo) async throws -> CGImage { throw CaptureError.windowGone }

    /// A picture of colours that change from pixel to pixel, different for every number.
    static func picture(_ number: Int, width: Int = 480, height: Int = 320) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        for at in 0..<(width * height) {
            bytes[at * 4] = UInt8(truncatingIfNeeded: at &* 7 &+ number &* 31)
            bytes[at * 4 + 1] = UInt8(truncatingIfNeeded: at / width &* 3 &+ number &* 17)
            bytes[at * 4 + 2] = UInt8(truncatingIfNeeded: (at ^ number) &* 13)
            bytes[at * 4 + 3] = 255
        }
        return context.makeImage()!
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
