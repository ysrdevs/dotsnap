import AppKit

/// The captures the app keeps: the newest first, each a picture file and what was drawn on it.
///
/// A capture's picture is never changed after it is taken. Marks and cropping are kept beside it and drawn
/// over it each time, so everything can still be moved or taken off later.
@MainActor
final class Library {
    static let shared = Library()
    static let changed = Notification.Name("DotsnapLibraryChanged")
    /// A small copy the list was waiting for is there. The object is its capture's id.
    static let thumbMade = Notification.Name("DotsnapThumbMade")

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
    /// Captures whose small copy the list waits for, the first wanted first, and whether one is being made.
    /// One at a time: each needs room for a whole screen while it is made.
    private var wanted: [String] = []
    private var making = false
    private let maker = DispatchQueue(label: "com.ysr.dotsnap.thumbs", qos: .userInitiated)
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
        if selected == nil { selected = shots.first?.id }
        announce()
    }

    /// Does `work` in line with the files being written. For checks: a slow disk, or a look at what is there.
    func inLine(_ work: @escaping @Sendable () -> Void) {
        writer.async(execute: work)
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

    /// A small copy with the marks on it, made on the spot if there is none.
    func thumb(_ id: String) -> CGImage? {
        if let there = thumbThere(id) { return there }
        guard let shot = shot(id), let picture = picture(id), let made = Render.thumb(shot, picture: picture, veil: veil(id)) else { return nil }
        keep(thumb: made, for: id)
        return made
    }

    /// The same for the list, which does not wait for a whole picture to be read from its file: nil means that
    /// the small copy has to be asked for with `makeThumbs`.
    func thumbAtOnce(_ id: String) -> CGImage? {
        pictures[id] != nil ? thumb(id) : thumbThere(id)
    }

    private func thumbThere(_ id: String) -> CGImage? {
        if let made = thumbs[id] { return made }
        guard !changed.contains(id), let read = PictureFile.read(thumbFile(id)) else { return nil }
        thumbs[id] = read
        return read
    }

    private func keep(thumb made: CGImage, for id: String) {
        thumbs[id] = made
        let file = thumbFile(id)
        writer.async {
            if let data = PictureFile.data(made, format: .png, scale: 1) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// Has missing small copies made in the background, in this order, in place of what was asked for before.
    func makeThumbs(_ ids: [String]) {
        wanted = ids
        makeNext()
    }

    private func makeNext() {
        guard !making, !wanted.isEmpty else { return }
        let id = wanted.removeFirst()
        guard thumbs[id] == nil, let shot = shot(id) else { return makeNext() }
        making = true
        let file = pictureFile(id)
        maker.async {
            let made = autoreleasepool { PictureFile.read(file).flatMap { Render.thumb(shot, picture: $0) } }
            DispatchQueue.main.async { MainActor.assumeIsolated { Library.shared.takeIn(made, of: shot) } }
        }
    }

    /// Takes in a small copy made in the background, if the capture still is what the copy was made of. If its
    /// marks were changed meanwhile the copy is dropped, and the list has asked for another by then.
    private func takeIn(_ made: CGImage?, of shot: Shot) {
        making = false
        if let made, thumbs[shot.id] == nil, self.shot(shot.id) == shot {
            keep(thumb: made, for: shot.id)
            NotificationCenter.default.post(name: Self.thumbMade, object: shot.id)
        }
        makeNext()
    }

    /// Keeps a capture's marks and cropping after a change.
    func update(_ shot: Shot) {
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
