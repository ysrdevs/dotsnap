import AppKit

/// Copying a capture.
@MainActor
enum Clipboard {
    /// The Mac's clipboard, or in a scratch home one of the run's own, so a check never replaces what the
    /// user has copied.
    static let board: NSPasteboard = App.scratchHome == nil ? .general : NSPasteboard(name: NSPasteboard.Name("com.ysr.dotsnap.scratch.\(getpid())"))

    /// Puts a picture on the clipboard as PNG and TIFF, which between them every app takes.
    @discardableResult
    static func copy(_ image: CGImage, scale: Double) -> Bool {
        guard let png = PictureFile.data(image, format: .png, scale: scale) else { return false }
        return write(png, PictureFile.tiff(image, scale: scale))
    }

    private static func write(_ png: Data, _ tiff: Data?) -> Bool {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff { item.setData(tiff, forType: .tiff) }
        board.clearContents()
        return board.writeObjects([item])
    }

    /// Empties the clipboard for a capture that has just been taken, and says how often it has changed by then.
    /// The picture gets there a moment later, once it is packed. Until then there is nothing to paste, and not
    /// something older that would be taken for the capture.
    static func claim() -> Int { board.clearContents() }

    /// Puts a new capture there, if nothing was done to the clipboard since it was claimed: whatever was copied
    /// meanwhile stays, and a newer capture has a claim of its own.
    static func fill(_ claim: Int, png: Data, tiff: Data?) {
        if board.changeCount == claim { _ = write(png, tiff) }
    }

    @discardableResult
    static func copy(_ id: String) -> Bool {
        guard let shot = Library.shared.shot(id), let image = Library.shared.rendered(id) else { return false }
        return copy(image, scale: shot.scale)
    }
}

/// Saving a capture as a file.
@MainActor
enum Exporter {
    enum Failure: LocalizedError {
        case nothing
        case folder(String)
        case write(String)
        case notAllowed(String)

        var errorDescription: String? {
            switch self {
            case .nothing: return "There is no picture to save."
            case .folder(let path): return "The folder \(path) cannot be written to."
            case .write(let why): return "The file could not be written: \(why)"
            case .notAllowed(let name): return "macOS has not allowed Dotsnap to put files in \(name). The switch is in System Settings, under Privacy & Security, Files and Folders."
            }
        }
    }

    /// A name in `folder` that is not taken: the plain one, or with 2, 3 and so on after it.
    nonisolated static func freeName(_ base: String, ext: String, in folder: URL) -> URL {
        var candidate = folder.appendingPathComponent("\(base).\(ext)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Writes the bytes of a saved file. Checks put a slow or a full disk in its place.
    nonisolated(unsafe) static var writeFile: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }

    /// Files go into the user's folder here, one after another in the order they were asked for. The folder may be on
    /// a slow disk or across a network, and nothing but the next file for it waits for that.
    nonisolated private static let folderLine = DispatchQueue(label: "com.ysr.dotsnap.folder", qos: .userInitiated)
    /// How many packed files may wait for the folder. When it is that far behind the library's queue waits for it,
    /// and with that the next capture, so that they do not fill the memory.
    nonisolated static let mostWaiting = 8
    nonisolated private static let room = DispatchSemaphore(value: mostWaiting)

    /// Waits until every file handed over so far is in the folder.
    static func flush() { folderLine.sync {} }

    /// Writes a capture as it is now into the chosen folder, in the chosen kind of file, and says where it went
    /// once the file is there. It is drawn and packed on the library's queue, after everything asked for before:
    /// one that is still to be saved by itself was first, and gets the first name. Whatever happens to the capture
    /// from here on, being marked or deleted, changes nothing about the file.
    static func save(_ id: String, format: FileFormat? = nil, to folder: URL? = nil, then done: @escaping @MainActor (Result<URL, Failure>) -> Void = { _ in }) {
        let library = Library.shared
        guard let shot = library.shot(id), let picture = library.picture(id) else { return done(.failure(.nothing)) }
        let format = format ?? Preferences.shared.format
        let folder = folder ?? Preferences.shared.saveFolder
        library.inBackground { save(shot, picture, as: format, to: folder, then: done) }
    }

    /// What was last said by `report`. For checks.
    static var reported: String?

    /// Says that a picture was not saved: on the window it was saved from, or by itself when that is closed by now
    /// or about to go because the app is quitting. A scratch home shows nothing: the words are kept for the checks.
    static func report(_ failure: Failure, on window: NSWindow? = nil) {
        reported = failure.localizedDescription
        guard App.scratchHome == nil else { return }
        let alert = NSAlert()
        alert.messageText = "The picture was not saved"
        alert.informativeText = failure.localizedDescription
        if let window, window.isVisible, !AppDelegate.quitting {
            alert.beginSheetModal(for: window)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// Saves a capture as it is handed over, and says on the main thread how it went. Called on the library's queue,
    /// which draws and packs it in its turn: the history's own file may be gone a moment later. Only the bytes go on
    /// to the folder's queue.
    nonisolated static func save(_ shot: Shot, _ picture: CGImage, as format: FileFormat, to folder: URL, then done: @escaping @MainActor (Result<URL, Failure>) -> Void) {
        let data = Render.image(shot, picture: picture).flatMap { PictureFile.data($0, format: format, scale: shot.scale) }
        room.wait()
        folderLine.async {
            autoreleasepool {
                let (result, tried) = write(data, of: shot, format, to: folder)
                Handback.leave {
                    if tried { FolderAccess.noteAsked(folder) }
                    done(result)
                }
            }
            room.signal()
        }
    }

    /// Writes the file, and says too whether it got as far as trying: writing into the Desktop, Documents or
    /// Downloads is what brings up macOS's question about that folder.
    nonisolated private static func write(_ data: Data?, of shot: Shot, _ format: FileFormat, to folder: URL) -> (result: Result<URL, Failure>, tried: Bool) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return (.failure(.folder(folder.path)), false)
        }
        guard let data else { return (.failure(.nothing), false) }
        let file = freeName(ShotWords.fileName(shot.date), ext: format.ext, in: folder)
        do {
            try writeFile(data, file)
            return (.success(file), true)
        } catch {
            if let place = FolderAccess.guarded(folder), !FolderAccess.reachable(place.root) { return (.failure(.notAllowed(place.name)), true) }
            return (.failure(.write(error.localizedDescription)), true)
        }
    }

    /// A file of the capture for dragging out, in a folder of the app's own that is emptied at launch.
    static func dragFile(_ id: String) -> URL? {
        guard let shot = Library.shared.shot(id), let image = Library.shared.rendered(id) else { return nil }
        let format = Preferences.shared.format
        guard let data = PictureFile.data(image, format: format, scale: shot.scale) else { return nil }
        let folder = dragFolder.appendingPathComponent(String(shot.id.prefix(8)), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(ShotWords.fileName(shot.date)).\(format.ext)")
        guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file
    }

    static var dragFolder: URL { App.home.appendingPathComponent("Dragged", isDirectory: true) }

    /// Files made for dragging belong to the last run: whoever took one has their own copy by now.
    static func emptyDragFolder() {
        try? FileManager.default.removeItem(at: dragFolder)
    }

    /// The folder's name as a button shows it.
    static func folderWords(_ folder: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = folder.path
        if path == home { return "Home" }
        return folder.lastPathComponent
    }

    /// Asks which folder captures are saved in. Never in a scratch home.
    static func chooseFolder(then done: @escaping () -> Void) {
        guard App.scratchHome == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = Preferences.shared.saveFolder
        panel.prompt = "Choose"
        panel.message = "Captures are saved in this folder."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            Preferences.shared.saveFolder = url
            done()
        }
    }

    static func reveal(_ file: URL) {
        guard App.scratchHome == nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

/// A view a capture can be dragged out of, as a file.
@MainActor
final class DragSource: NSObject, NSDraggingSource {
    static let shared = DragSource()
    /// How many drags were started in this run. For checks.
    private(set) var started = 0

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    /// The item a drag of this capture carries: its file, shown as its small picture.
    func item(for id: String, frame: CGRect) -> NSDraggingItem? {
        guard let file = Exporter.dragFile(id) else { return nil }
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        let picture = Library.shared.thumb(id).map { NSImage(cgImage: $0, size: frame.size) }
        item.setDraggingFrame(frame, contents: picture)
        return item
    }

    /// Starts dragging a capture out of a view. Not in a scratch home, where nothing must reach the real Mac.
    func begin(_ id: String, from view: NSView, frame: CGRect, event: NSEvent) {
        guard let item = item(for: id, frame: frame) else { return }
        started += 1
        guard App.scratchHome == nil else { return }
        view.beginDraggingSession(with: [item], event: event, source: self)
    }
}
