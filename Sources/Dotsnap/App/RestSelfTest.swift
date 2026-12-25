import AppKit

/// The checks of what the app lets go of while nobody looks (`Rest`). Part of `core`.
@MainActor
enum RestSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static var library: Library { .shared }
    private static var main: MainWindow { .shared }
    private static var pane: EditorPane { main.root.editor }
    private static var canvas: CanvasView { pane.canvas }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    @discardableResult
    private static func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2000 {
            if condition() { return true }
            await wait(0.005)
        }
        return condition()
    }

    /// Long enough for a picture to be read back and compared, when it is to be seen that none is let go.
    private static func given() async { await wait(0.6) }

    /// Every file of the home, and when it was last written.
    private static func files() -> [String: Date] {
        library.flush()
        var found: [String: Date] = [:]
        for case let file as URL in FileManager.default.enumerator(at: App.home, includingPropertiesForKeys: [.contentModificationDateKey]) ?? .init() {
            // The settings are written by macOS whenever it likes.
            guard !file.path.contains("/Library/") else { continue }
            found[file.path] = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return found
    }

    private static func file(_ id: String) -> URL { library.folder.appendingPathComponent("\(id).png") }

    /// A picture no other is like: stripes, and a corner that can be seen through.
    private static func picture(_ seed: Int, width: Int = 1600, height: Int = 1000) -> CGImage {
        Dots.bitmap(size: CGSize(width: width, height: height), scale: 1) { context in
            for x in stride(from: 0, to: width, by: 8) {
                context.setFillColor(RGB(UInt32((x * 7919 + seed * 104_729) & 0xFFFFFF)).cg(x < 80 ? 0.4 : 1))
                context.fill(CGRect(x: x, y: 0, width: 8, height: height))
            }
        }!
    }

    private static func add(_ seed: Int) -> (id: String, picture: CGImage) {
        let made = picture(seed)
        return (library.add(made, mode: .screen, source: "Test", scale: 2).id, made)
    }

    static func run() async {
        let patience = Rest.patience, limit = Preferences.shared.historyLimit
        defer { Rest.patience = patience; Preferences.shared.historyLimit = limit }
        Rest.patience = .infinity
        same()
        CardController.shared.dismiss()
        PinController.shared.closeAll()
        await work()
        await kept()
        await moments()
        await after()
        await unopened()
    }

    private static func same() {
        let one = picture(1, width: 300, height: 700)
        func changed(_ x: Int, _ y: Int) -> CGImage {
            Dots.bitmap(size: CGSize(width: 300, height: 700), scale: 1) { context in
                Render.put(one, in: CGRect(x: 0, y: 0, width: 300, height: 700), context)
                context.setFillColor(RGB(0x123456).cg())
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }!
        }
        let read = PictureFile.data(one, format: .png, scale: 2).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        check(read?.isSame(as: one) == true, "a picture read back from its file is the same to the last pixel, see-through parts and all")
        check([(0, 0), (299, 0), (0, 699), (299, 699), (150, 255), (150, 256), (150, 443), (150, 444)].allSatisfy { !changed($0.0, $0.1).isSame(as: one) }, "and one pixel that differs, wherever it is, is found")
        check(!picture(1, width: 300, height: 699).isSame(as: one), "as is another size")
    }

    /// The work on a capture goes on where it was, whatever was let go meanwhile.
    private static func work() async {
        main.show()
        check(!Rest.isAway, "somebody looks while the window is open")
        main.close()
        check(Rest.isAway, "and nobody once it is closed")
        guard let shot = await Capturer.run(.screen) else { return check(false, "a capture to work on") }
        await until { CardController.shared.isShowing }
        CardController.shared.dismiss()
        let taken = library.picture(shot.id)!
        main.edit(shot.id)
        main.window.layoutIfNeeded()
        let editor = canvas.editor!
        var hide = Mark(kind: .hide, a: CGPoint(x: 200, y: 200), b: CGPoint(x: 900, y: 700))
        hide.style = .blur
        editor.add(hide); editor.commit()
        editor.add(Mark(kind: .arrow, a: CGPoint(x: 1000, y: 900), b: CGPoint(x: 1500, y: 1200))); editor.commit()
        editor.add(Mark(kind: .box, a: CGPoint(x: 1600, y: 300), b: CGPoint(x: 1900, y: 600))); editor.commit()
        editor.undo()
        canvas.setZoom(canvas.fit * 2.3)
        canvas.finishDrawing()
        // Words are being typed when the window closes: they are kept, and that way forward is over.
        func look() -> (Data, String) {
            let state = "\(editor.shot) \(editor.tool) \(String(describing: editor.selected)) \(String(describing: editor.cropDraft)) \(editor.canUndo) \(editor.canRedo) \(canvas.zoom) \(canvas.sheetFrame)"
            return (canvas.drawnImage?.bytes().map { Data($0) } ?? Data(), state)
        }
        library.flush()
        await until { library.thumb(shot.id) != nil }
        Rest.now()
        await given()
        check(library.holdsAsTaken(shot.id) && editor.picture === taken && canvas.halvesReady > 0, "with the window open nothing is let go")

        for (name, prepare) in [
            ("marks, an undone one and a closer look", { }),
            ("a half-made crop", { editor.tool = .crop; editor.cropDraft = CGRect(x: 100, y: 120, width: 1300, height: 900); canvas.redraw() }),
            ("a tool and a chosen mark", { editor.tool = .select; editor.selected = editor.shot.marks.last?.id; canvas.showAll(); canvas.finishDrawing() }),
        ] as [(String, () -> Void)] {
            prepare()
            // Each time it is held as it was taken again.
            let one = library.holdsAsTaken(shot.id)
            main.close()
            let before = look(), rendered = editor.rendered()?.bytes(), there = files()
            Rest.now()
            await until { !library.holdsAsTaken(shot.id) }
            check(!one || editor.picture !== taken, "with the window closed the picture as it was taken is let go")
            check(library.picture(shot.id) === editor.picture && editor.veil.picture === editor.picture && canvas.halvesReady == 0, "everywhere it was held, and the smaller copies with it")
            check(files() == there, "letting go writes, changes and removes no file")
            main.show()
            main.window.layoutIfNeeded()
            let now = look()
            check(canvas.editor === editor && now.1 == before.1, "\(name) are there when the window opens again")
            check(now.0 == before.0 && !now.0.isEmpty, "and what is on show is the same to the byte from the first moment")
            canvas.forgetGround()
            canvas.redraw()
            check(look().0 == before.0, "drawn again from nothing it is too")
            check(editor.rendered()?.bytes() == rendered, "and so is what Copy and Save hand out, hidden part included")
            await until { canvas.halvesReady > 0 }
            check(canvas.halvesReady > 0, "the smaller copies are made again")
        }
        let marks = editor.shot.marks.count
        editor.redo()
        check(editor.shot.marks.count == marks + 1, "what was undone before can be done again after")
        editor.undo(); editor.undo()
        check(editor.shot.marks.count == marks - 1, "and there is a way back past the closing")
        editor.redo()
        editor.tool = .text
        canvas.press(at: canvas.toView(CGPoint(x: 1200, y: 400)))
        canvas.type("Kept")
        main.close()
        Rest.now()
        await given()
        main.show()
        check(canvas.editor === editor && editor.shot.marks.last?.text == "Kept" && library.shot(shot.id)?.marks.last?.text == "Kept", "words being typed as the window closed are kept as a mark")
        main.close()
    }

    /// Nothing goes that could not be read back.
    private static func kept() async {
        // A slow disk: the file is not there yet.
        let gate = DispatchSemaphore(value: 0)
        library.inLine { gate.wait() }
        let slow = add(10)
        Rest.now()
        await given()
        check(library.holdsAsTaken(slow.id) && library.picture(slow.id) === slow.picture, "a capture that is still to be written is held as it was taken")
        gate.signal()
        library.flush()
        Rest.now()
        check(await until { !library.holdsAsTaken(slow.id) } && library.picture(slow.id)?.isSame(as: slow.picture) == true, "and let go once its file is there")

        // A full disk, or a folder that cannot be written to: the file never comes.
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.folder.path)
        let full = add(11)
        library.flush()
        Rest.now()
        await given()
        check(!FileManager.default.fileExists(atPath: file(full.id).path) && library.holdsAsTaken(full.id) && library.picture(full.id) === full.picture, "one that could not be written is held for as long as it was before")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.folder.path)

        // Files that are not what was written.
        let gone = add(12), cut = add(13), other = add(14)
        library.flush()
        try? FileManager.default.removeItem(at: file(gone.id))
        if let data = try? Data(contentsOf: file(cut.id)) { try? data.prefix(data.count * 2 / 3).write(to: file(cut.id)) }
        try? PictureFile.data(picture(15), format: .png, scale: 2)?.write(to: file(other.id))
        Rest.now()
        await given()
        check([gone, cut, other].allSatisfy { library.holdsAsTaken($0.id) && library.picture($0.id) === $0.picture }, "one whose file is gone, cut short or another picture is held too")
        [gone, cut, other, full].forEach { library.remove($0.id) }

        // What the list has no small copy of would need the whole picture the moment the window opens.
        let two = [add(16), add(17)]
        library.flush()
        library.letGo(but: two[1].id) { _, _ in }
        await until { !library.holdsAsTaken(two[0].id) }
        await given()
        check(!library.holdsAsTaken(two[0].id) && library.holdsAsTaken(two[1].id), "one that is to be kept is, and the others go")
    }

    /// The moments at which it could go wrong.
    private static func moments() async {
        // The corner's buttons and a capture being chosen need what they work on.
        let shot = add(20)
        library.flush()
        CardController.shared.show(library.shot(shot.id)!)
        Rest.now()
        await given()
        check(library.holdsAsTaken(shot.id), "while a capture is shown in the corner nothing is let go")
        CardController.shared.dismiss()
        let choosing = Task { @MainActor in await Capturer.run(.area) }
        await until { OverlayController.shared.isOpen }
        Rest.now()
        await given()
        check(library.holdsAsTaken(shot.id), "nor while one is being chosen")
        OverlayController.shared.cancel()
        _ = await choosing.value

        // The window opens while the picture is being read back.
        Rest.now()
        main.show()
        await given()
        check(library.holdsAsTaken(shot.id) && canvas.editor?.picture === shot.picture && canvas.halvesReady > 0, "a window opened at the very moment of letting go finds everything as it was")
        main.close()

        // Deleted while it is being read back, at one point of that or another.
        var doomed: [(id: String, picture: CGImage)] = []
        for delay in [0, 0.002, 0.004, 0.008, 0.016, 0.03] {
            let one = add(21 + doomed.count)
            library.flush()
            Rest.now()
            if delay > 0 { await wait(delay) }
            library.remove(one.id)
            doomed.append(one)
        }
        await given()
        library.flush()
        check(doomed.allSatisfy { library.picture($0.id) == nil && !library.holdsAsTaken($0.id) && !FileManager.default.fileExists(atPath: file($0.id).path) }, "a capture deleted meanwhile stays deleted")

        // Captures one after another, faster than anything is let go.
        Rest.patience = 0.7
        var quick: [(id: String, picture: CGImage)] = []
        for seed in 30..<34 {
            quick.append(add(seed))
            library.flush()
            await wait(0.25)
        }
        check(quick.allSatisfy { library.holdsAsTaken($0.id) && library.picture($0.id) === $0.picture }, "captures in quick succession let nothing go in between")
        check(await until { quick.allSatisfy { !library.holdsAsTaken($0.id) } }, "a while after the last one all of them are let go by themselves")
        check(quick.allSatisfy { library.picture($0.id)?.isSame(as: $0.picture) == true }, "and each is the picture it was")
        check(library.unpack(but: quick[3].id) == 3 && library.unpack(but: nil) == 0, "those that are not on show are unpacked in the background as the window opens, once")
        // Only closing the window asks again after it was open.
        let last = add(35)
        main.show()
        library.flush()
        await wait(1.2)
        check(library.holdsAsTaken(last.id), "an open window is left alone, however long it is open")
        main.close()
        check(await until { !library.holdsAsTaken(last.id) }, "and closing it is enough")
        Rest.patience = .infinity
    }

    /// Whatever happens later to what was let go.
    private static func after() async {
        let shot = add(40)
        library.flush()
        Rest.now()
        await until { !library.holdsAsTaken(shot.id) }
        // Quitting now loses nothing: another run reads the same.
        let shots = library.shots
        library.flush()
        library.load()
        check(library.shots == shots && PictureFile.read(file(shot.id))?.isSame(as: shot.picture) == true, "an app that quits while nobody looks leaves every capture as it was")
        // Somebody empties the folder behind the app's back.
        try? FileManager.default.removeItem(at: file(shot.id))
        check(library.rendered(shot.id)?.isSame(as: shot.picture) == true, "a file taken away after that is not missed until the app quits")
        PinController.shared.pin(shot.id)
        check(PinController.shared.pins.count == 1, "and the capture can still be pinned")
        PinController.shared.closeAll()

        // The history is cleared with the window closed: nothing of it stays behind.
        main.show()
        main.window.layoutIfNeeded()
        main.close()
        library.clear()
        Rest.now()
        check(canvas.editor == nil && canvas.drawnImage == nil && pane.editor == nil, "after the history was cleared the closed window holds none of it")
        library.flush()
        check(((try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []).filter { $0.hasSuffix(".png") }.isEmpty, "and no file of it is left")
        // The checks after this one want some captures.
        for seed in 50..<54 { _ = add(seed) }
        library.flush()
    }

    /// The first time the window opens can be long after the captures.
    private static func unopened() async {
        main.close()
        // The one window there is, as it was before it was ever laid out.
        canvas.editor = nil
        canvas.rest()
        canvas.frame = .zero
        let shot = add(60)
        library.flush()
        check(canvas.editor?.shot.id == shot.id && canvas.drawnImage == nil, "a window that never was open has nothing drawn yet")
        Rest.now()
        let drawn = canvas.drawnImage?.bytes()
        check(drawn != nil, "once nothing has happened for a while it has")
        await until { !library.holdsAsTaken(shot.id) }
        main.show()
        main.window.layoutIfNeeded()
        check(canvas.drawnImage?.bytes() == drawn, "and that is what it opens with")
        main.close()
    }
}
