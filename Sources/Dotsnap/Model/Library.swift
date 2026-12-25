import AppKit

/// The captures the app keeps: the newest first, each a picture file and what was drawn on it.
///
/// A capture's picture is never changed after it is taken. Marks and cropping are kept beside it and drawn
/// over it each time, so everything can still be moved or taken off later.
@MainActor
final class Library {
    static let shared = Library()
    static let changed = Notification.Name("DotsnapLibraryChanged")

    private(set) var shots: [Shot] = []
    /// The capture the window shows.
    var selected: String? { didSet { if selected != oldValue { announce() } } }

    let folder: URL
    private var index: URL { folder.appendingPathComponent("captures.json") }
    private var pictures: [String: CGImage] = [:]
    private var recent: [String] = []
    private var thumbs: [String: CGImage] = [:]
    /// Captures marked or cropped in this run: the file of their small copy may still be the one from before.
    private var changed: Set<String> = []
    private var veils: [String: Veil] = [:]
    /// A capture whose file is not known to be on disk: this is the only copy of it there is.
    private struct Unwritten {
        var picture: CGImage
        /// Set when writing the file went wrong: its bytes, if it got as far as packing them.
        var failed = false
        var png: Data?
    }
    private var unwritten: [String: Unwritten] = [:]
    /// How many captures have no file yet. For checks.
    var waiting: Int { unwritten.count }
    /// The new capture that is not yet everywhere it goes: the clipboard, its file here, and packed for the folder.
    /// There is never more than one, and it is not marked or cropped before it is.
    var underway: String?
    /// Writes a capture's picture. Checks put a slow or a full disk in its place.
    var writeFile: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    /// Everything that is done with a capture away from the main thread is done here, one thing after another
    /// in the order it was asked for: a large screen takes a moment to pack.
    private let writer = DispatchQueue(label: "com.ysr.dotsnap.library", qos: .utility)

    private init() {
        folder = App.home.appendingPathComponent("Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func shot(_ id: String?) -> Shot? {
        guard let id else { return nil }
        return shots.first { $0.id == id }
    }

    /// Reads what an earlier run left. A capture whose picture is gone is forgotten.
    func load() {
        guard let data = try? Data(contentsOf: index), let read = try? JSONDecoder().decode([Shot].self, from: data) else { return }
        shots = read.filter { FileManager.default.fileExists(atPath: pictureFile($0.id).path) }
        if selected == nil { selected = shots.first?.id }
        announce()
    }

    private func pictureFile(_ id: String) -> URL { folder.appendingPathComponent("\(id).png") }
    private func thumbFile(_ id: String) -> URL { folder.appendingPathComponent("\(id).small.png") }

    private func announce() {
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func keep() {
        guard let data = try? JSONEncoder().encode(shots) else { return }
        let index = index
        writer.async { try? data.write(to: index, options: .atomic) }
    }

    /// Waits until everything asked for so far is on disk. For checks, and before the app quits.
    func flush() {
        writer.sync {}
    }

    /// Waits for that, then for the user's folder, and does what they left for the main thread. The library's queue
    /// hands files to the folder's and never the other way round, so it is the one to be waited for first.
    func settle() {
        repeat {
            flush()
            Exporter.flush()
        } while Handback.take()
    }

    /// Waits for the new capture that is still on its way, if there is one. Its file for the user's folder is packed
    /// by then, and nothing done to the capture can change it any more: writing it is not waited for.
    func settleNew() {
        guard underway != nil else { return }
        repeat { flush() } while Handback.take()
    }

    /// Takes in a new capture, puts it first and chooses it.
    @discardableResult
    func add(_ picture: CGImage, mode: CaptureMode, source: String, scale: Double, date: Date = Date()) -> Shot {
        add(picture, mode: mode, source: source, scale: scale, date: date) { _ in }
    }

    /// The same for a capture just taken. `packed` gets the untouched picture as PNG, away from the main
    /// thread, before that is written.
    func add(_ picture: CGImage, mode: CaptureMode, source: String, scale: Double, date: Date = Date(), packed: @escaping (Data) -> Void) -> Shot {
        let shot = Shot(date: date, mode: mode, source: source, width: picture.width, height: picture.height, scale: scale)
        shots.insert(shot, at: 0)
        remember(picture, for: shot.id)
        writeAgain()
        unwritten[shot.id] = Unwritten(picture: picture)
        let file = pictureFile(shot.id), id = shot.id, writeFile = writeFile
        inBackground {
            let png = PictureFile.data(picture, format: .png, scale: scale)
            if let png { packed(png) }
            let written = Self.write(png, to: file, writeFile)
            Handback.leave { Library.shared.wrote(id, written, written ? nil : png) }
        }
        trim()
        keep()
        // Choosing it is what announces it.
        selected = shot.id
        return shot
    }

    /// Does something with a capture away from the main thread, after everything asked for before it.
    func inBackground(_ work: @escaping () -> Void) {
        writer.async(qos: .userInitiated, flags: .enforceQoS) { autoreleasepool { work() } }
    }

    nonisolated private static func write(_ png: Data?, to file: URL, _ writeFile: (Data, URL) throws -> Void) -> Bool {
        guard let png else { return false }
        return (try? writeFile(png, file)) != nil
    }

    /// Lets go of a new capture's picture once its file is there. One that could not be written is kept,
    /// packed, until it can be.
    private func wrote(_ id: String, _ written: Bool, _ png: Data?) {
        guard unwritten[id] != nil else { return }
        if written {
            unwritten[id] = nil
            return
        }
        unwritten[id]?.failed = true
        if let png, let small = PictureFile.read(png) {
            unwritten[id]?.png = png
            unwritten[id]?.picture = small
        }
    }

    /// Tries again to write what could not be written, and says whether there was anything. Every new capture
    /// does this, and so does quitting.
    @discardableResult
    func writeAgain() -> Bool {
        let failed = unwritten.filter(\.value.failed)
        guard !failed.isEmpty else { return false }
        for (id, held) in failed {
            guard let shot = shot(id) else { continue }
            unwritten[id]?.failed = false
            let file = pictureFile(id), writeFile = writeFile
            inBackground {
                let png = held.png ?? PictureFile.data(held.picture, format: .png, scale: shot.scale)
                let written = Self.write(png, to: file, writeFile)
                Handback.leave { Library.shared.wrote(id, written, written ? nil : png) }
            }
        }
        // The list of captures is likely to have failed with them.
        keep()
        return true
    }

    private func remember(_ picture: CGImage, for id: String) {
        pictures[id] = picture
        recent.removeAll { $0 == id }
        recent.append(id)
        // A handful of open pictures is plenty; a full screen is some tens of megabytes.
        while recent.count > 4 {
            let old = recent.removeFirst()
            pictures[old] = nil
            veils[old] = nil
        }
    }

    /// A capture's untouched picture.
    func picture(_ id: String) -> CGImage? {
        if let held = pictures[id] {
            recent.removeAll { $0 == id }
            recent.append(id)
            return held
        }
        // Until its file is whole a picture is here, however many came after it.
        if let held = unwritten[id]?.picture {
            remember(held, for: id)
            return held
        }
        guard let read = PictureFile.read(pictureFile(id)) else { return nil }
        remember(read, for: id)
        return read
    }

    func veil(_ id: String) -> Veil? {
        if let made = veils[id], pictures[id] != nil { return made }
        guard let picture = picture(id) else { return nil }
        let veil = Veil(picture)
        veils[id] = veil
        return veil
    }

    /// The capture as it is copied, saved and pinned: cropped, with its marks.
    func rendered(_ id: String) -> CGImage? {
        guard let shot = shot(id), let picture = picture(id) else { return nil }
        return Render.image(shot, picture: picture, veil: veil(id))
    }

    /// A small copy for the list, with the marks on it.
    func thumb(_ id: String) -> CGImage? {
        if let made = thumbs[id] { return made }
        if !changed.contains(id), let read = PictureFile.read(thumbFile(id)) {
            thumbs[id] = read
            return read
        }
        guard let shot = shot(id), let picture = picture(id), let made = Render.thumb(shot, picture: picture, veil: veil(id)) else { return nil }
        keep(thumb: made, for: id)
        return made
    }

    private func keep(thumb made: CGImage, for id: String) {
        thumbs[id] = made
        let file = thumbFile(id)
        writer.async {
            if let data = PictureFile.data(made, format: .png, scale: 1) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// Whether a capture has its small copy already: the list makes one at once when there is a list.
    func hasThumb(_ id: String) -> Bool { thumbs[id] != nil }

    /// Takes in a small copy of a capture as it was taken, made in the background. One of a capture that was
    /// deleted meanwhile is of no use any more.
    func keep(newThumb made: CGImage, for id: String) {
        if thumbs[id] == nil, shot(id) != nil { keep(thumb: made, for: id) }
    }

    /// Keeps a capture's marks and cropping after a change. A new capture is first handed out as it was taken,
    /// so the picture without what is drawn on it now goes nowhere after this.
    func update(_ shot: Shot) {
        settleNew()
        guard let at = shots.firstIndex(where: { $0.id == shot.id }), shots[at] != shot else { return }
        shots[at] = shot
        thumbs[shot.id] = nil
        changed.insert(shot.id)
        let small = thumbFile(shot.id)
        writer.async { try? FileManager.default.removeItem(at: small) }
        keep()
        announce()
    }

    func remove(_ id: String) {
        guard let at = shots.firstIndex(where: { $0.id == id }) else { return }
        shots.remove(at: at)
        forget(id)
        if selected == id { selected = shots.indices.contains(at) ? shots[at].id : shots.last?.id }
        keep()
        announce()
    }

    func clear() {
        let all = shots.map(\.id)
        shots = []
        all.forEach(forget)
        selected = nil
        keep()
        announce()
    }

    /// Lets go of the oldest captures past the number the history keeps.
    func trim() {
        let limit = max(Preferences.shared.historyLimit, 1)
        guard shots.count > limit else { return }
        let gone = shots[limit...].map(\.id)
        shots = Array(shots[..<limit])
        gone.forEach(forget)
        if let selected, gone.contains(selected) { self.selected = shots.first?.id }
    }

    /// These are the app's own copies in its own folder. A file the user saved somewhere is never touched.
    private func forget(_ id: String) {
        pictures[id] = nil
        unwritten[id] = nil
        veils[id] = nil
        thumbs[id] = nil
        changed.remove(id)
        recent.removeAll { $0 == id }
        let files = [pictureFile(id), thumbFile(id)]
        writer.async { files.forEach { try? FileManager.default.removeItem(at: $0) } }
    }

    /// How much room the kept captures take on disk.
    var bytes: Int64 {
        flush()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
