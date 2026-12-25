import AppKit

/// The checks of what waits for the folder captures are saved in, which may be on a slow disk or across a
/// network, and of what does not. Part of `core`.
@MainActor
enum FolderSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static var library: Library { .shared }
    private static var preferences: Preferences { .shared }
    private static let files = FileManager.default

    /// The folder as a disk that takes its time: each file waits until it is let in.
    final class Door: @unchecked Sendable {
        private let lock = NSLock(), gate = DispatchSemaphore(value: 0)
        private var isOpen = false, isFull = false, late = false, knocks = 0, seen: [String] = []
        /// The names of the files, in the order they came.
        var names: [String] { lock.withLock { seen } }
        /// How many files have come as far as the door.
        var came: Int { lock.withLock { knocks } }
        /// Whether a file was waited for in vain: something stood still that had to go on.
        var gaveUp: Bool { lock.withLock { late } }

        func write(_ data: Data, _ file: URL) throws {
            lock.withLock { knocks += 1 }
            if !lock.withLock({ isOpen }), gate.wait(timeout: .now() + 3) == .timedOut { lock.withLock { late = true } }
            if lock.withLock({ isFull }) { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: file, options: .atomic)
            lock.withLock { seen.append(file.lastPathComponent) }
        }

        func letIn(_ count: Int) { for _ in 0..<count { gate.signal() } }
        func setFull(_ full: Bool) { lock.withLock { isFull = full } }
        func open() {
            lock.withLock { isOpen = true }
            letIn(100)
        }
    }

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
    private static func historyFile(_ id: String) -> URL { library.folder.appendingPathComponent("\(id).png") }

    static func run() async {
        let before = Screens.source, folder = preferences.saveFolder, limit = preferences.historyLimit
        let aside = App.home.appendingPathComponent("Kept from the folder", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.moveItem(at: folder, to: aside)
        let normally = Exporter.writeFile, history = library.writeFile
        let source = NumberedScreen()
        Screens.source = source
        preferences.savesAfterCapture = true
        MainWindow.shared.close()
        defer {
            library.settle()
            Exporter.writeFile = normally
            library.writeFile = history
            Screens.source = before
            preferences.savesAfterCapture = false
            preferences.historyLimit = limit
            library.clear()
            library.settle()
            CardController.shared.dismiss()
            try? files.removeItem(at: folder)
            try? files.moveItem(at: aside, to: folder)
        }
        /// Puts a shut door before the folder. Everything asked for so far is written first.
        func shut() -> Door {
            library.settle()
            try? files.removeItem(at: folder)
            let door = Door()
            Exporter.writeFile = { try door.write($0, $1) }
            return door
        }
        func names() -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func bytes(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }
        /// The names files asked for in this order have to have.
        func due(_ shots: [Shot]) -> [String] {
            var taken: [String] = []
            for shot in shots {
                let base = ShotWords.fileName(shot.date)
                var name = "\(base).png", number = 2
                while taken.contains(name) { name = "\(base) \(number).png"; number += 1 }
                taken.append(name)
            }
            return taken
        }
        func capture() async -> Shot { await Capturer.run(.screen) ?? Shot(mode: .screen, source: "none", width: 1, height: 1, scale: 1) }
        func handedOut() async -> Bool { await until { library.underway == nil } }
        let hidden = Mark(kind: .hide, a: CGPoint(x: 40, y: 40), b: CGPoint(x: 200, y: 140))

        // Three captures, a mark and a Save, all while the folder has not taken the first file.
        var door = shut()
        var shots: [Shot] = [], pictures: [CGImage] = [], first = true, inCorner = true, held = true
        var marked = Shot(mode: .screen, source: "none", width: 1, height: 1, scale: 1)
        for number in 0..<3 {
            shots.append(await capture())
            pictures.append(source.last)
            // The third is drawn on at once, and that waits until it can be pasted.
            if number == 2 {
                marked = shots[2]
                marked.marks = [hidden]
                library.update(marked)
            }
            let there = await handedOut()
            first = first && there && Clipboard.board.data(forType: .png) == packed(source.last)
            inCorner = inCorner && CardController.shared.view?.id == shots.last?.id
            held = held && (try? Data(contentsOf: historyFile(shots.last!.id))) == packed(source.last)
        }
        check(first && names().isEmpty, "with a folder that takes no file yet, each of three captures can be pasted all the same")
        check(inCorner, "each is shown in the corner")
        check(held && library.waiting == 0, "and each is in the history's file")
        check(library.shots.prefix(3).map(\.id) == shots.reversed().map(\.id), "the newest first")
        check(library.shot(marked.id)?.marks == [hidden] && names().isEmpty && !door.gaveUp, "and the newest can be drawn on at once")
        var answers = 0
        Exporter.save(marked.id) { if case .success = $0 { answers += 1 } }
        shots.append(await capture())
        pictures.append(source.last)
        check(await handedOut() && Clipboard.board.data(forType: .png) == packed(source.last) && answers == 0 && names().isEmpty, "a capture right after a Save by hand can be pasted before that file is written")
        let changes = Clipboard.board.changeCount
        check(!door.gaveUp, "and nothing waited for the folder meanwhile")
        door.open()
        library.settle()
        let asked = [shots[0], shots[1], shots[2], marked, shots[3]]
        let wanted = [Render.image(shots[0], picture: pictures[0]), Render.image(shots[1], picture: pictures[1]), Render.image(shots[2], picture: pictures[2]), Render.image(marked, picture: pictures[2]), Render.image(shots[3], picture: pictures[3])].map(packed)
        check(door.names == due(asked) && names() == due(asked).sorted() && answers == 1, "then the folder gets every file, in the order they were asked for, none over another")
        check(due(asked).map(bytes) == wanted && wanted[2] != wanted[3], "each as the capture was when it was asked for: what is hidden is not in the one saved after")
        check(Clipboard.board.changeCount == changes, "and the clipboard is left alone by files that come late")

        // Deleted and cleared while the folder has yet to take the file.
        door = shut()
        door.open()
        let old = await capture(), oldBytes = packed(Render.image(old, picture: source.last))
        // Enough of them that the first is not in memory any more: it is read from the history's file.
        for _ in 0..<5 { _ = await capture() }
        door = shut()
        let brief = await capture(), briefly = source.last
        Exporter.save(old.id) { if case .success = $0 { answers += 1 } }
        library.clear()
        library.flush()
        check(library.shots.isEmpty && !files.fileExists(atPath: historyFile(old.id).path) && !files.fileExists(atPath: historyFile(brief.id).path) && names().isEmpty, "the history can be cleared before the folder has taken a file")
        door.open()
        library.settle()
        check(door.names == due([brief, old]) && due([brief, old]).map(bytes) == [packed(Render.image(brief, picture: briefly)), oldBytes] && oldBytes != nil && answers == 2, "and what was to be saved from it is there all the same")

        // Quitting with files that wait, and a slow disk under the history too.
        door = shut()
        door.open()
        Exporter.writeFile = { [door] in usleep(30_000); try door.write($0, $1) }
        library.writeFile = { usleep(20_000); try history($0, $1) }
        shots = []
        pictures = []
        for _ in 0..<3 {
            shots.append(await capture())
            pictures.append(source.last)
        }
        Exporter.save(shots[0].id)
        AppDelegate.shared?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        check(names() == due(shots + [shots[0]]).sorted() && zip(due(shots), zip(shots, pictures)).allSatisfy { name, one in bytes(name) == packed(Render.image(one.0, picture: one.1)) }, "an app that quits writes every file that waits for the folder first")
        check(zip(shots, pictures).allSatisfy { shot, picture in (try? Data(contentsOf: historyFile(shot.id))) == packed(picture) } && Clipboard.board.data(forType: .png) == packed(source.last) && library.waiting == 0, "and has every capture in the history and the newest on the clipboard")
        library.writeFile = history

        // A folder that is full, cannot be made or goes away while files wait for it.
        door = shut()
        door.setFull(true)
        _ = await capture()
        var told: [String] = []
        Exporter.save(library.shots[0].id) { if case .failure(let failure) = $0 { told.append(failure.localizedDescription) } }
        _ = await capture()
        check(await handedOut() && told.isEmpty && Capturer.lastError == nil, "a full folder is not known of before it is written to")
        door.open()
        library.settle()
        check(told.count == 1 && told[0].hasPrefix("The file could not be written") && Capturer.lastError?.hasPrefix("The file could not be written") == true && names().isEmpty, "then each file that did not fit is told of")
        check(library.waiting == 0 && library.shots.prefix(2).allSatisfy { files.fileExists(atPath: historyFile($0.id).path) }, "and the captures are in the history")
        door.setFull(false)
        door = shut()
        shots = [await capture(), await capture(), await capture()]
        await until { door.came == 1 }
        try? files.removeItem(at: folder)
        door.open()
        library.settle()
        check(door.names == due(Array(shots[1...])) && names() == door.names.sorted() && Capturer.lastError?.hasPrefix("The file could not be written") == true, "one that is taken away while a file is written is made again for the ones after, and that one is told of")
        door = shut()
        try? Data().write(to: folder)
        told = []
        Exporter.save(shots[0].id) { if case .failure(let failure) = $0 { told.append(failure.localizedDescription) } }
        let kept = await capture()
        library.settle()
        check(told == ["The folder \(folder.path) cannot be written to."] && Capturer.lastError == told.first && door.names.isEmpty && Clipboard.board.data(forType: .png) == packed(source.last) && files.fileExists(atPath: historyFile(kept.id).path), "one that cannot be made is told of in the same words, and the capture is everywhere else")
        try? files.removeItem(at: folder)

        // Files that come faster than the folder takes them do not pile up without end.
        door = shut()
        answers = 0
        for _ in 0..<Exporter.mostWaiting { Exporter.save(kept.id) { if case .success = $0 { answers += 1 } } }
        library.flush()
        check(!door.gaveUp && names().isEmpty, "\(Exporter.mostWaiting) files may wait for the folder")
        let passed = DispatchSemaphore(value: 0)
        func hasPassed(within seconds: Double) -> Bool { passed.wait(timeout: .now() + seconds) == .success }
        Exporter.save(kept.id) { if case .success = $0 { answers += 1 } }
        library.inBackground { passed.signal() }
        check(!hasPassed(within: 0.15), "the next is waited for, and with it whatever comes after")
        door.letIn(1)
        check(hasPassed(within: 2) && !door.gaveUp, "until the folder has taken one")
        door.open()
        library.settle()
        let all = due(Array(repeating: kept, count: Exporter.mostWaiting + 1))
        check(door.names == all && answers == all.count, "and all of them are there in the end")
    }
}

/// A screen that shows another picture every time it is looked at.
@MainActor
final class NumberedScreen: ScreenSource {
    /// The picture handed over last.
    private(set) var last = NumberedScreen.picture(0)
    private(set) var grabs = 0
    /// Called when a picture is asked for, and while it is being taken.
    var onGrab: () -> Void = {}
    var during: (() async throws -> Void)?

    func screens() -> [ScreenInfo] { [ScreenInfo(id: 1, name: "Test", frame: CGRect(x: 0, y: 0, width: 240, height: 160), scale: 2)] }
    func windows() -> [WindowInfo] { [] }
    func pointer() -> CGPoint { .zero }
    func grab(_ window: WindowInfo) async throws -> CGImage { throw CaptureError.windowGone }
    func grab(_ screen: ScreenInfo) async throws -> CGImage {
        onGrab()
        grabs += 1
        let picture = Self.picture(grabs)
        last = picture
        if let during {
            self.during = nil
            try await during()
        }
        return picture
    }

    private static func picture(_ number: Int) -> CGImage {
        Dots.bitmap(size: CGSize(width: 480, height: 320), scale: 1) { context in
            for x in stride(from: 0, to: 480, by: 4) {
                context.setFillColor(RGB(UInt32((x * 7919 + number * 104_729) & 0xFFFFFF)).cg())
                context.fill(CGRect(x: x, y: 0, width: 4, height: 320))
            }
        }!
    }
}
