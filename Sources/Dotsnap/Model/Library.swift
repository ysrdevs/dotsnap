import AppKit

/// The captures the app keeps: the newest first, each a picture file and what was drawn on it.
///
/// A capture's picture is never changed after it is taken. Marks and cropping are kept beside it and drawn
/// over it each time, so everything can still be moved or taken off later.
@MainActor
final class Library {
    static let shared = Library()
    static let changed = Notification.Name("DotsnapLibraryChanged")
    /// A small copy was made. The object is its capture's id.
    static let thumbMade = Notification.Name("DotsnapThumbMade")

    private(set) var shots: [Shot] = []
    /// The capture the window shows.
    var selected: String? { didSet { if selected != oldValue { announce() } } }

    let folder: URL
    private var index: URL { folder.appendingPathComponent("captures.json") }
    private var pictures: [String: CGImage] = [:]
    private var recent: [String] = []
    private var thumbs: [String: CGImage] = [:]
    private var veils: [String: Veil] = [:]
    /// How often a capture's marks or cropping were changed in this run. A small copy counts only for as long
    /// as this number is the one it was begun with.
    private var changes: [String: Int] = [:]
    /// Captures whose small copy is still to be made, the first wanted first, and those it is being made for.
    private var wanted: [String] = []
    private var making: Set<String> = []
    /// How many are made at once: each needs room for a whole screen while it is made.
    private static let mostMade = 2
    /// The most that were being made at one time. For checks.
    private(set) var mostMaking = 0
    private let maker = DispatchQueue(label: "com.ysr.dotsnap.thumbs", attributes: .concurrent)
    /// Files are written one after another, off the main thread: a large screen takes a moment to pack.
    private let writer = DispatchQueue(label: "com.ysr.dotsnap.library", qos: .utility)
    /// Whether the marks on disk are the last ones asked for. Used on the writer alone.
    private final class Kept: @unchecked Sendable { var last = true }
    private let kept = Kept()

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
        let index = index, kept = kept
        writer.async { kept.last = (try? data.write(to: index, options: .atomic)) != nil }
    }

    /// Waits until everything asked for so far is on disk. For checks, and before the app quits.
    func flush() {
        writer.sync {}
    }

    /// Does `work` in line with the files being written. For checks: a slow disk, or a look at what is there.
    func inLine(_ work: @escaping @Sendable () -> Void) {
        writer.async(execute: work)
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
        makeThumbSoon(shot.id)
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

    /// The same for the list, which does not wait for a picture to be unpacked: nil means that the copy has
    /// to be asked for with `makeThumbs`. One whose marks have just changed is made here from the open
    /// picture, so the list keeps up with the drawing.
    func thumbAtOnce(_ id: String) -> CGImage? {
        changes[id] != nil && pictures[id] != nil ? thumb(id) : thumbThere(id)
    }

    /// The small copy in memory, or in its file. After a change the file is not looked at again in this run:
    /// the writer may not have come to taking the old one away.
    private func thumbThere(_ id: String) -> CGImage? {
        if let made = thumbs[id] { return made }
        guard changes[id] == nil, let read = PictureFile.read(thumbFile(id)) else { return nil }
        thumbs[id] = read
        return read
    }

    /// Keeps a small copy that shows the capture as it is now. Its file is written after the marks it was made
    /// with, and not at all when those could not be: a small copy on disk always goes with the marks on disk.
    private func keep(thumb made: CGImage, for id: String) {
        thumbs[id] = made
        let file = thumbFile(id), kept = kept
        writer.async {
            guard kept.last, let data = PictureFile.data(made, format: .png, scale: 1) else { return }
            try? data.write(to: file, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.thumbMade, object: id)
    }

    /// Has missing small copies made in the background, in this order, in place of what was asked for before.
    func makeThumbs(_ ids: [String]) {
        wanted = ids
        makeNext()
    }

    /// A new capture gets its small copy a moment later, when whoever took it is done with it.
    private func makeThumbSoon(_ id: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.wanted.contains(id) else { return }
            self.wanted.append(id)
            self.makeNext()
        }
    }

    private func makeNext() {
        while making.count < Self.mostMade, !wanted.isEmpty {
            let id = wanted.removeFirst()
            guard thumbs[id] == nil, !making.contains(id), let shot = shot(id) else { continue }
            making.insert(id)
            mostMaking = max(mostMaking, making.count)
            let change = changes[id], file = pictureFile(id), held = pictures[id]
            let maker = maker, writer = writer
            // A copy the list waits for is made at once. One of a picture in memory is of a new capture as a rule.
            let haste: DispatchQoS = held == nil ? .userInitiated : .utility
            @Sendable func make(_ picture: CGImage?) {
                let made = autoreleasepool { picture.flatMap { Render.thumb(shot, picture: $0) } }
                DispatchQueue.main.async { MainActor.assumeIsolated { Library.shared.made(made, for: id, change: change) } }
            }
            maker.async(qos: haste, flags: .enforceQoS) {
                if let picture = held ?? PictureFile.read(file) { return make(picture) }
                // It is still to be written: once more when its turn has come.
                writer.async { maker.async(qos: haste, flags: .enforceQoS) { make(PictureFile.read(file)) } }
            }
        }
    }

    /// Takes in a small copy made in the background. If the marks have changed since it was begun it is
    /// thrown away and made again.
    private func made(_ made: CGImage?, for id: String, change: Int?) {
        making.remove(id)
        if shot(id) != nil, thumbs[id] == nil {
            if changes[id] != change {
                wanted.insert(id, at: 0)
            } else if let made {
                keep(thumb: made, for: id)
            }
        }
        makeNext()
    }

    /// Keeps a capture's marks and cropping after a change.
    func update(_ shot: Shot) {
        guard let at = shots.firstIndex(where: { $0.id == shot.id }), shots[at] != shot else { return }
        shots[at] = shot
        thumbs[shot.id] = nil
        changes[shot.id, default: 0] += 1
        // The old small copy goes before the new marks are written, so no launch can find the two together.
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
        changes[id] = nil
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
