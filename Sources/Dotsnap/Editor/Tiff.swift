import AppKit

/// Makes the TIFF for the clipboard so that it does not weigh on the app's memory.
///
/// A TIFF is as large as the picture unpacked, 59 MB for a 5K screen, and it is held for as long as the capture
/// is on the clipboard, which may be all day. macOS's own writer also makes it in blocks of memory that stay
/// with the app after they are let go, one more with every copy.
///
/// Here the pixels go a few rows at a time into a file without a name, and what is handed out is that file, seen
/// as memory. macOS keeps in memory what it has room for and reads the rest again when it is asked for. The file
/// loses its name before anything is written into it, so nothing can find it and it is gone with the last hold on
/// it, also when the app quits or crashes. It holds what is put on the clipboard and nothing else.
///
/// The file is to the byte the one macOS writes: the pixels as they are, and behind them a page that says what
/// they are. The page comes from macOS's own TIFF of the picture's first rows, with the real height put in, and
/// those rows have to be the same here as there. For a picture of any other kind, and whenever something does not
/// work out, a full disk say, the answer is nil and macOS writes it.
enum Tiff {
    /// A smaller picture is left to macOS: it weighs little.
    static let least = 1 << 20

    /// The picture as a TIFF, or nil when macOS has to write it. `sample` has macOS write one.
    static func mapped(_ image: CGImage, in folder: URL = App.scratchHome ?? FileManager.default.temporaryDirectory,
                       write: (Int32, UnsafeRawPointer, Int, off_t) -> Int = pwrite, sample: (CGImage) -> Data?) -> Data? {
        let width = image.width, height = image.height
        let opaque: Bool
        switch image.alphaInfo {
        case .premultipliedFirst, .premultipliedLast: opaque = false
        case .noneSkipFirst, .noneSkipLast: opaque = true
        default: return nil
        }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.decode == nil, !image.isMask,
              let space = image.colorSpace, space.model == .rgb else { return nil }
        // Without a see-through part macOS leaves out the fourth byte.
        let line = width * (opaque ? 3 : 4)
        guard line * height >= least else { return nil }

        // macOS cuts the pixels into pieces of about 128 KB. Two of them show how many rows it puts in one.
        let few = (1 << 18) / line + 2
        guard few < height, let top = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: few)),
              let small = sample(top).map({ [UInt8]($0) }), let page = page(from: small, few: few, height: height, line: line) else { return nil }

        // The rows are drawn as the file holds them, red first. In the picture's own colours that is a copy.
        let rows = min(max(few, (1 << 20) / (width * 4)), height)
        guard let desk = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                   bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue), let drawn = desk.data else { return nil }
        desk.setBlendMode(.copy)
        desk.interpolationQuality = .none

        var name = Array(folder.appendingPathComponent("copy.XXXXXX").path.utf8CString)
        let file = mkstemp(&name)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard unlink(name) == 0 else { return nil }
        func put(_ bytes: UnsafeRawPointer, _ count: Int, at start: Int) -> Bool {
            var done = 0
            while done < count {
                let more = write(file, bytes + done, count - done, off_t(start + done))
                guard more > 0 else { return false }
                done += more
            }
            return true
        }

        var y = 0
        while y < height {
            let count = min(rows, height - y)
            desk.draw(image, in: CGRect(x: 0, y: rows - height + y, width: width, height: height))
            if opaque {
                let bytes = drawn.assumingMemoryBound(to: UInt8.self)
                for i in 0..<width * count {
                    bytes[i * 3] = bytes[i * 4]
                    bytes[i * 3 + 1] = bytes[i * 4 + 1]
                    bytes[i * 3 + 2] = bytes[i * 4 + 2]
                }
            }
            if y == 0, !small.withUnsafeBytes({ memcmp($0.baseAddress! + 8, drawn, few * line) == 0 }) { return nil }
            guard put(drawn, count * line, at: 8 + y * line) else { return nil }
            y += count
        }
        let start = table(height, line), size = start + page.count
        guard put(Array(small[0..<4]) + number(start, 4), 8, at: 0), put(page, page.count, at: start),
              let seen = mmap(nil, size, PROT_READ, MAP_PRIVATE, file, 0), seen != MAP_FAILED else { return nil }
        return Data(bytesNoCopy: seen, count: size, deallocator: .custom { bytes, count in munmap(bytes, count) })
    }

    /// Where the page starts: behind the pixels, at an even place.
    private static func table(_ height: Int, _ line: Int) -> Int { (8 + height * line + 1) & ~1 }

    /// A number as the file holds it, the large end first.
    private static func number(_ value: Int, _ bytes: Int) -> [UInt8] {
        (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// The page macOS wrote behind the first few rows of a picture, for all of its rows. Nil when anything in it
    /// is not known here, or not where it is expected.
    static func page(from small: [UInt8], few: Int, height: Int, line: Int) -> [UInt8]? {
        let old = table(few, line), new = table(height, line)
        func short(_ at: Int) -> Int { Int(small[at]) << 8 | Int(small[at + 1]) }
        func long(_ at: Int) -> Int { short(at) << 16 | short(at + 2) }
        guard new < 1 << 31, small.count > old + 2, small[0] == 0x4D, small[1] == 0x4D, short(2) == 42, long(4) == old else { return nil }
        let count = short(old), behind = old + 2 + count * 12 + 4
        guard small.count >= behind, long(behind - 4) == 0 else { return nil }

        // Every entry says what it is, how its values are written, how many there are, and the values, or where
        // they are when they do not fit in four bytes.
        struct Entry { var tag, kind, count, at: Int; var value: [UInt8] }
        var entries: [Entry] = []
        for i in 0..<count {
            let at = old + 2 + i * 12
            guard known.contains(short(at)), let each = [3: 2, 4: 4, 5: 8, 7: 1][short(at + 2)] else { return nil }
            var entry = Entry(tag: short(at), kind: short(at + 2), count: long(at + 4), at: 0, value: Array(small[(at + 8)..<(at + 12)]))
            if entry.count * each > 4 {
                entry.at = long(at + 8)
                guard entry.at >= behind, entry.at + entry.count * each <= small.count else { return nil }
                entry.value = Array(small[entry.at..<(entry.at + entry.count * each)])
            }
            entries.append(entry)
        }
        // Each thing is said once, in the order of the numbers, and the two tables that are written anew are there.
        guard zip(entries, entries.dropFirst()).allSatisfy({ $0.tag < $1.tag }), [273, 279].allSatisfy({ tag in entries.contains { $0.tag == tag } }) else { return nil }
        func only(_ tag: Int, _ kind: Int) -> Int? {
            guard let entry = entries.first(where: { $0.tag == tag }), entry.kind == kind, entry.count == 1 else { return nil }
            return entry.value.prefix(kind == 3 ? 2 : 4).reduce(0) { $0 << 8 | Int($1) }
        }
        guard only(257, 3) == few, height < 1 << 16, only(259, 3) == 1, let rows = only(278, 3), rows > 0, rows < few else { return nil }
        /// Where the pieces the pixels are cut into start, and how long each is.
        func pieces(_ height: Int) -> (starts: [UInt8], sizes: [UInt8]) {
            let firsts = Array(stride(from: 0, to: height, by: rows))
            return (firsts.flatMap { number(8 + $0 * line, 4) }, firsts.flatMap { number(min(rows, height - $0) * line, 4) })
        }
        let was = pieces(few), now = pieces(height)
        for i in entries.indices {
            switch entries[i].tag {
            case 257: entries[i].value = number(height, 2) + [0, 0]
            case 273, 279:
                let starts = entries[i].tag == 273
                guard entries[i].kind == 4, entries[i].value == (starts ? was.starts : was.sizes) else { return nil }
                entries[i].value = starts ? now.starts : now.sizes
                entries[i].count = entries[i].value.count / 4
            default: break
            }
        }

        // What did not fit stands behind the entries, one after another with nothing between, in an order of its own.
        var rest: [UInt8] = [], next = behind
        for i in entries.indices.filter({ entries[$0].at > 0 }).sorted(by: { entries[$0].at < entries[$1].at }) {
            guard entries[i].at == next else { return nil }
            next += entries[i].tag == 273 || entries[i].tag == 279 ? was.starts.count : entries[i].value.count
            let place = number(new + behind - old + rest.count, 4)
            rest += entries[i].value
            entries[i].value = place
        }
        guard next == small.count else { return nil }
        return number(count, 2) + entries.flatMap { number($0.tag, 2) + number($0.kind, 2) + number($0.count, 4) + $0.value } + [0, 0, 0, 0] + rest
    }

    /// What macOS says about a picture of the kind written here: its size, how its colours are laid out, the
    /// pieces it is cut into, its dots per inch, its see-through part and its colour profile.
    private static let known: Set<Int> = [256, 257, 258, 259, 262, 266, 273, 274, 277, 278, 279, 282, 283, 284, 296, 338, 339, 34675]
}
