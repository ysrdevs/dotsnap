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

    /// A new capture's claim to the clipboard, made when it is taken. Its picture gets there a moment later,
    /// once it is packed.
    struct Turn {
        fileprivate let number: Int
        /// How often the clipboard had changed by then.
        fileprivate let changes: Int
    }

    private static var turns = 0
    /// The last capture that was put there, and how often the clipboard had changed after it.
    private static var last = (number: 0, changes: -1)

    static func turn() -> Turn {
        turns += 1
        return Turn(number: turns, changes: board.changeCount)
    }

    /// Packs a new capture and hands it to the clipboard. Not for the main thread.
    nonisolated static func copy(_ packing: Packing, _ turn: Turn) {
        let shot = packing.shot
        guard let copied = packing.copied(shot) else { return }
        Handback.leave {
            // Marked or cropped since: what was hidden in the meantime is not handed out any more.
            guard packing.shot == shot else {
                Library.shared.inBackground { copy(packing, turn) }
                return
            }
            put(copied.png, copied.tiff, turn)
        }
    }

    /// Whatever was copied after the capture was taken stays, and so does a newer capture.
    private static func put(_ png: Data, _ tiff: Data?, _ turn: Turn) {
        let changes = board.changeCount
        guard turn.number > last.number, changes == turn.changes || changes == last.changes else { return }
        _ = write(png, tiff)
        last = (turn.number, board.changeCount)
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
    nonisolated static func freeName(_ base: String, ext: String, in folder: URL, besides claimed: Set<String> = []) -> URL {
        var candidate = folder.appendingPathComponent("\(base).\(ext)")
        var number = 2
        while claimed.contains(candidate.path) || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Writes a capture into the chosen folder, in the chosen kind of file, and says where it went.
    static func save(_ id: String, format: FileFormat? = nil, to folder: URL? = nil) -> Result<URL, Failure> {
        guard let shot = Library.shared.shot(id), let image = Library.shared.rendered(id) else { return .failure(.nothing) }
        let format = format ?? Preferences.shared.format
        let folder = folder ?? Preferences.shared.saveFolder
        let (result, tried) = write(shot, format, to: folder) { PictureFile.data(image, format: format, scale: shot.scale) }
        if tried { FolderAccess.noteAsked(folder) }
        return result
    }

    /// Files are saved one after another. macOS's question about a folder, or a slow disk, holds up only this.
    static let saver = DispatchQueue(label: "com.ysr.dotsnap.saver", qos: .userInitiated)

    nonisolated private static let room = DispatchSemaphore(value: Packing.most)

    /// Saves a new capture without holding up the main thread, and says there how it went.
    static func save(_ packing: Packing, as format: FileFormat, to folder: URL, then done: @escaping @MainActor (Result<URL, Failure>) -> Void) {
        room.wait()
        saver.async {
            defer { room.signal() }
            autoreleasepool {
                let (result, tried) = write(packing.shot, format, to: folder) {
                    var shot = packing.shot
                    var data = packing.saved(shot, as: format)
                    // Marked or cropped since: what was hidden in the meantime is not written any more.
                    while packing.shot != shot {
                        shot = packing.shot
                        data = packing.saved(shot, as: format)
                    }
                    return data
                }
                Handback.leave {
                    if tried { FolderAccess.noteAsked(folder) }
                    done(result)
                }
            }
        }
    }

    /// Waits until the new captures that are to be saved have been.
    static func flush() {
        saver.sync {}
    }

    nonisolated private static let naming = NSLock()
    /// Files that are being written: their names are taken, though nothing is there yet.
    nonisolated(unsafe) private static var claimed: Set<String> = []

    /// Writes the file, and says too whether it got as far as trying: writing into the Desktop, Documents or
    /// Downloads is what brings up macOS's question about that folder.
    nonisolated static func write(_ shot: Shot, _ format: FileFormat, to folder: URL, _ pack: () -> Data?) -> (result: Result<URL, Failure>, tried: Bool) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return (.failure(.folder(folder.path)), false)
        }
        guard let data = pack() else { return (.failure(.nothing), false) }
        let file = naming.withLock {
            let free = freeName(ShotWords.fileName(shot.date), ext: format.ext, in: folder, besides: claimed)
            claimed.insert(free.path)
            return free
        }
        defer { naming.withLock { _ = claimed.remove(file.path) } }
        do {
            try data.write(to: file, options: .atomic)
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
