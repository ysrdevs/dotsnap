import AppKit

/// A capture that has just been taken, on its way to the history, the clipboard and the folder.
///
/// Packing a large screen takes a good part of a second, so it is done away from the main thread, and the
/// untouched picture is packed once for everybody those bytes are for.
///
/// Whoever wants bytes names the capture as it stands, with its marks and its cropping, and gets that and
/// nothing older. The untouched picture's bytes are the history's own file. Anybody else gets them only for a
/// capture nothing was done to: once a part is hidden or cropped away it is drawn and packed again.
final class Packing: @unchecked Sendable {
    /// How many captures may wait to be packed, and how many to be saved. Each is some tens of megabytes, so
    /// a burst that gets further ahead than this waits for the first of them.
    static let most = 4

    /// The untouched picture.
    let picture: CGImage
    private let lock = NSLock()
    private var standing: Shot
    private let making = NSLock()
    private var bytes: Data?
    /// The saved file is made of the same bytes as the history's.
    private let shared: Bool
    /// How many files are still to be made of those bytes. After the last one they are let go of.
    private var wanted: Int

    /// `format` is the kind of file the capture is saved as by itself, or nil when it is not.
    init(_ shot: Shot, picture: CGImage, savedAs format: FileFormat? = nil) {
        self.picture = picture
        standing = shot
        shared = format == .png && Render.isDrawn(picture)
        wanted = shared ? 2 : 1
    }

    /// The capture as it stands. The library keeps it up to date while there is still something to hand out.
    var shot: Shot {
        get { lock.withLock { standing } }
        set { lock.withLock { standing = newValue } }
    }

    /// The untouched picture as PNG, for the history: packed for the first who asks, and the next one waits.
    func untouched() -> Data? {
        making.withLock {
            if let bytes { return bytes }
            bytes = PictureFile.data(picture, format: .png, scale: shot.scale)
            return bytes
        }
    }

    /// One of the files made of the untouched picture's bytes has got them.
    func used() {
        making.withLock {
            wanted -= 1
            if wanted <= 0 { bytes = nil }
        }
    }

    /// What the clipboard gets for the capture as `shot` has it.
    func copied(_ shot: Shot) -> (png: Data, tiff: Data?)? {
        if shot.isUntouched { return untouched().map { ($0, PictureFile.tiff(picture, scale: shot.scale)) } }
        guard let drawn = Render.image(shot, picture: picture) else { return nil }
        return PictureFile.data(drawn, format: .png, scale: shot.scale).map { ($0, PictureFile.tiff(drawn, scale: shot.scale)) }
    }

    /// What the saved file holds for the capture as `shot` has it.
    func saved(_ shot: Shot, as format: FileFormat) -> Data? {
        if shared, format == .png, shot.isUntouched {
            defer { used() }
            return untouched()
        }
        return Render.image(shot, picture: picture).flatMap { PictureFile.data($0, format: format, scale: shot.scale) }
    }
}

/// What work done elsewhere leaves for the main thread, in the order it was left. It is done at the main
/// thread's next turn, or sooner by whoever waits for it: an app that quits has no next turn.
enum Handback {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var left: [@MainActor () -> Void] = []

    static func leave(_ work: @escaping @MainActor () -> Void) {
        lock.withLock { left.append(work) }
        DispatchQueue.main.async { MainActor.assumeIsolated { _ = take() } }
    }

    /// Does what has been left so far, and says whether there was anything.
    @MainActor
    static func take() -> Bool {
        let work = lock.withLock { () -> [@MainActor () -> Void] in
            defer { left = [] }
            return left
        }
        // A picture's bytes are large: they go now, and not at the next event, which may be long in coming.
        for one in work { autoreleasepool { one() } }
        return !work.isEmpty
    }
}
