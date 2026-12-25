import AppKit

/// The checks of a capture that begins while the last one is still on its way to where it goes. Part of `core`.
@MainActor
enum NextCaptureSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static var library: Library { .shared }
    private static var preferences: Preferences { .shared }
    private static var overlay: OverlayController { .shared }
    private static var corner: CardController { .shared }
    private static var board: NSPasteboard { Clipboard.board }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    @discardableResult
    private static func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1000 {
            if condition() { return true }
            await wait(0.002)
        }
        return condition()
    }

    private static func packed(_ image: CGImage?) -> Data? { image.flatMap { PictureFile.data($0, format: .png, scale: 2) } }
    private static func isThere(_ id: String) -> Bool { FileManager.default.fileExists(atPath: library.folder.appendingPathComponent("\(id).png").path) }

    /// Holds up the library's queue until it is let go. A check that goes wrong lets it go in the end.
    private static func hold() -> () -> Void {
        let gate = DispatchSemaphore(value: 0)
        library.inBackground { _ = gate.wait(timeout: .now() + 3) }
        return { gate.signal() }
    }

    /// Lets go in a moment, while the main thread waits.
    private static func soon(_ release: @escaping () -> Void) { DispatchQueue.global().asyncAfter(deadline: .now() + 0.06) { release() } }

    static func run() async {
        let before = Screens.source, history = library.writeFile, taken = Capturer.taken
        let source = NumberedScreen()
        Screens.source = source
        MainWindow.shared.close()
        library.settle()
        defer {
            Capturer.settle()
            library.writeFile = history
            Screens.source = before
            Capturer.taken = taken
            library.clear()
            library.settle()
            corner.dismiss()
        }
        var shown: [String] = []
        Capturer.taken = { shot, screen in
            shown.append(shot.id)
            taken(shot, screen)
        }

        // The screen is looked at when the shortcut is pressed, whatever the last capture is still waiting for.
        for mode in [CaptureMode.screen, .area, .window] {
            var release = hold()
            guard let first = await Capturer.run(.screen) else { check(false, "a capture can be taken"); return }
            let firstPicture = source.last
            var early = false, open = false
            source.onGrab = {
                early = library.underway == first.id && board.data(forType: .png) == nil && !isThere(first.id)
                soon(release)
            }
            let next = Task { @MainActor in await Capturer.run(mode) }
            if mode != .screen {
                await until { overlay.isOpen }
                open = library.underway == nil && isThere(first.id) && board.data(forType: .png) == packed(firstPicture) && shown.last == first.id
                overlay.views.first?.onPick(mode == .area ? .area(source.screens()[0], CGRect(x: 10, y: 10, width: 100, height: 60)) : nil)
            }
            let second = await next.value
            source.onGrab = {}
            check(early, "\(["the whole screen", "an area", "a window"][mode == .screen ? 0 : mode == .area ? 1 : 2]) is captured from what is there when its shortcut is pressed, with the last capture still to be packed")
            switch mode {
            case .screen:
                Capturer.settle()
                check(second != nil && library.shots.prefix(2).map(\.id) == [second?.id, first.id] && shown.suffix(2) == [first.id, second?.id] && corner.view?.id == second?.id, "and the two come into the history and the corner in their order")
                check(board.data(forType: .png) == packed(source.last) && library.picture(first.id)?.bytes() == firstPicture.bytes() && second.flatMap { library.picture($0.id) }?.bytes() == source.last.bytes(), "the newer one on the clipboard, each with its own picture")
            case .area:
                check(open, "by the time there is something to choose, the last capture is everywhere it goes")
                Capturer.settle()
                check(second?.width == 200 && board.data(forType: .png) == packed(Trim.crop(source.last, to: CGRect(x: 10, y: 10, width: 100, height: 60), scale: 2)), "and what is chosen is cut from the picture of that moment")
            case .window:
                check(open && second == nil && library.shots.first?.id == first.id && board.data(forType: .png) == packed(firstPicture), "one that is given up leaves the last capture where it is")
            }
            // The shortcut again while choosing, as ever.
            guard mode != .screen else { continue }
            release = hold()
            _ = await Capturer.run(.screen)
            source.onGrab = { soon(release) }
            let given = Task { @MainActor in await Capturer.run(mode) }
            await until { overlay.isOpen }
            let again = await Capturer.run(mode)
            let nothing = await given.value
            source.onGrab = {}
            check(again == nil && nothing == nil && !overlay.isOpen && !Capturer.busy, "the shortcut pressed again while choosing gives it up")
        }

        // Three, as fast as they can be taken, on a history's disk that takes its time.
        library.writeFile = { usleep(40_000); try history($0, $1) }
        shown = []
        var three: [(Shot, CGImage)] = []
        for _ in 0..<3 { if let shot = await Capturer.run(.screen) { three.append((shot, source.last)) } }
        Capturer.settle()
        check(three.count == 3 && shown == three.map(\.0.id) && library.shots.prefix(3).map(\.id) == three.map(\.0.id).reversed() && corner.view?.id == three.last?.0.id && board.data(forType: .png) == packed(three.last?.1), "three captures in a row come into the history, the corner and the clipboard in their order")
        check(three.allSatisfy { shot, picture in (try? Data(contentsOf: library.folder.appendingPathComponent("\(shot.id).png"))) == packed(picture) }, "and each has its file")
        library.writeFile = history

        // The corner comes up while the next picture is taken: it must not get into it.
        for goesWrong in [false, true] {
            shown = []
            corner.dismiss()
            let release = hold()
            guard var first = await Capturer.run(.screen) else { check(false, "a capture can be taken"); return }
            var quiet = false
            source.during = {
                release()
                await until { library.underway == nil }
                await wait(0.02)
                quiet = library.underway == nil && !corner.isShowing && shown.isEmpty
                // Marked and pressed again meanwhile.
                first.marks = [Mark(kind: .hide, a: CGPoint(x: 40, y: 40), b: CGPoint(x: 200, y: 140))]
                library.update(first)
                _ = await Capturer.run(.screen)
                if goesWrong { throw CaptureError.failed("on purpose") }
            }
            let second = await Capturer.run(.screen)
            source.during = nil
            check(quiet, "a capture that is ready while the screen is being pictured does not come up in the corner before that is done")
            if goesWrong {
                check(second == nil && shown == [first.id] && corner.view?.id == first.id && Capturer.lastError?.contains("on purpose") == true, "it does then, also when the picture could not be taken")
            } else {
                Capturer.settle()
                check(second != nil && shown == [first.id, second?.id] && corner.view?.id == second?.id, "it does then, and gives way to the new one")
            }
            check(library.shot(first.id)?.marks == first.marks && library.thumb(first.id)?.bytes() == library.picture(first.id).flatMap { Render.thumb(first, picture: $0) }?.bytes(), "what was drawn on it meanwhile is kept, and seen in its small copy")
        }

        // Quitting while the screen is being pictured.
        _ = hold()
        let last = await Capturer.run(.screen), lastPicture = source.last
        var ended = false
        source.during = {
            AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            ended = last.map { isThere($0.id) } == true && board.data(forType: .png) == packed(lastPicture) && library.waiting == 0
        }
        _ = await Capturer.run(.screen)
        source.during = nil
        check(ended, "an app that quits while it pictures the screen has the last capture everywhere")

        // A history's disk that takes its time holds up neither the clipboard nor the corner.
        Capturer.settle()
        corner.dismiss()
        let disk = DispatchSemaphore(value: 0)
        library.writeFile = { _ = disk.wait(timeout: .now() + 3); try history($0, $1) }
        let slow = await Capturer.run(.screen)
        await until { corner.isShowing }
        check(slow != nil && corner.view?.id == slow?.id && board.data(forType: .png) == packed(source.last) && slow.map { isThere($0.id) } == false, "a capture can be pasted and is in the corner before the history's file is written")
        check(slow.flatMap { library.rendered($0.id) }?.bytes() == slow.flatMap { Render.image($0, picture: source.last) }?.bytes() && library.waiting == 1, "it is held until then, and can be saved, copied and dragged out")
        disk.signal()
        Capturer.settle()
        check(slow.map { isThere($0.id) } == true && library.waiting == 0, "and the file comes")
        corner.dismiss()
        library.writeFile = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let full = await Capturer.run(.screen)
        library.settle()
        check(full != nil && corner.view?.id == full?.id && library.waiting == 1, "with a full disk it is in the corner too")
    }
}
