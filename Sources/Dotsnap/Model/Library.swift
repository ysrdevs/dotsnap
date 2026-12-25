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
    private var veils: [String: Veil] = [:]
    /// Large pictures read from their file and not unpacked yet: drawing one the first time takes a moment.
    private var packed: Set<String> = []
    /// The captures of an earlier run as they were read, each until it is changed.
    private var asRead: [String: Shot] = [:]
    /// Files are written one after another, off the main thread: a large screen takes a moment to pack.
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
        asRead = Dictionary(shots.map { ($0.id, $0) }) { first, _ in first }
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

    /// Takes in a new capture, puts it first and chooses it.
    @discardableResult
    func add(_ picture: CGImage, mode: CaptureMode, source: String, scale: Double, date: Date = Date()) -> Shot {
        let shot = Shot(date: date, mode: mode, source: source, width: picture.width, height: picture.height, scale: scale)
        shots.insert(shot, at: 0)
        remember(picture, for: shot.id)
        let file = pictureFile(shot.id)
        writer.async {
            if let data = PictureFile.data(picture, format: .png, scale: scale) { try? data.write(to: file, options: .atomic) }
        }
        trim()
        keep()
        selected = shot.id
        announce()
        return shot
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
        // A picture that is still being written is in `pictures`, so the file is whole by the time it is read.
        guard let read = PictureFile.read(pictureFile(id)) else { return nil }
        remember(read, for: id)
        // A small one is unpacked within a frame.
        if read.width * read.height > 1_000_000 { packed.insert(id) }
        return read
    }

    /// Whether drawing this picture of a capture would first have to unpack it.
    func isPacked(_ id: String, _ picture: CGImage) -> Bool { packed.contains(id) && pictures[id] === picture }

    /// Says that a picture has been drawn. One let go of and read again since is another, still packed.
    func setUnpacked(_ id: String, _ picture: CGImage) {
        if pictures[id] === picture { packed.remove(id) }
    }

    /// The small copy in memory, if it is sure to show the capture as it is now. That is so only while nothing
    /// was changed since the captures were read: there has been no other copy then. After a change the old one
    /// can turn up again until its file is gone, and what was hidden since would be seen in it.
    func smallCopy(_ id: String) -> CGImage? {
        guard let shot = shot(id), asRead[id] == shot else { return nil }
        return thumbs[id]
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
        if let read = PictureFile.read(thumbFile(id)) {
            thumbs[id] = read
            return read
        }
        guard let shot = shot(id), let picture = picture(id), let made = Render.thumb(shot, picture: picture, veil: veil(id)) else { return nil }
        thumbs[id] = made
        let file = thumbFile(id)
        writer.async {
            if let data = PictureFile.data(made, format: .png, scale: 1) { try? data.write(to: file, options: .atomic) }
        }
        return made
    }

    /// Keeps a capture's marks and cropping after a change.
    func update(_ shot: Shot) {
        guard let at = shots.firstIndex(where: { $0.id == shot.id }), shots[at] != shot else { return }
        shots[at] = shot
        asRead[shot.id] = nil
        thumbs[shot.id] = nil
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
        veils[id] = nil
        thumbs[id] = nil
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
