import CoreGraphics
import Foundation
import zlib

/// Packs a picture as a PNG on several cores, where ImageIO uses one.
///
/// The picture is cut into strips of whole rows. Each strip is filtered and packed by itself and ends on a
/// whole byte, so the strips laid end to end are one ordinary stream, and any reader reads it as any PNG.
/// Everything before the pixels (size, colours, dots per inch) is ImageIO's own, asked for with one pixel of
/// the picture, so a file says what it always said.
///
/// Only pictures laid out the way the screen and `Render` hand them over are packed here: eight bits, four
/// bytes to a pixel, red or blue first, the see-through part multiplied in or not used. For every other
/// picture, and whenever something does not work out, the answer is nil and ImageIO packs it. A picture must
/// not carry a mask of its own (`CGImage.masking`), which cannot be seen from here; none in the app does.
enum Packer {
    /// No more threads than this for one picture. The caller is one of them.
    static let most = 8
    /// About how many bytes of pixels a strip holds. Smaller strips pack less well, and larger ones leave the
    /// last thread working alone. It does not depend on the Mac, so a picture is the same file on every Mac.
    static let strip = 1 << 18
    /// A smaller picture is packed by ImageIO before the threads would have started.
    static let least = 1 << 20

    /// The picture as a PNG, or nil when it has to be packed by ImageIO. `sample` packs a picture with
    /// ImageIO, with everything the file is to say about itself.
    static func png(_ image: CGImage, threads: Int = most, least: Int = least, sample: (CGImage) -> Data?) -> Data? {
        let width = image.width, height = image.height, row = image.bytesPerRow
        guard width > 0, height > 0, width < 1 << 24, height < 1 << 24, width * height * 4 >= least,
              image.bitsPerComponent == 8, image.bitsPerPixel == 32, row >= width * 4,
              image.colorSpace?.model == .rgb, image.pixelFormatInfo == .packed, !image.bitmapInfo.contains(.floatComponents),
              !image.isMask, image.decode == nil else { return nil }
        let blueFirst: Bool, opaque: Bool
        switch (image.byteOrderInfo, image.alphaInfo) {
        case (.orderDefault, .premultipliedLast), (.order32Big, .premultipliedLast): (blueFirst, opaque) = (false, false)
        case (.orderDefault, .noneSkipLast), (.order32Big, .noneSkipLast): (blueFirst, opaque) = (false, true)
        case (.order32Little, .premultipliedFirst): (blueFirst, opaque) = (true, false)
        case (.order32Little, .noneSkipFirst): (blueFirst, opaque) = (true, true)
        default: return nil
        }
        guard let one = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)), let small = sample(one),
              let head = head(of: small, width: width, height: height, opaque: opaque),
              let pixels = image.dataProvider?.data, CFDataGetLength(pixels) >= row * (height - 1) + width * 4,
              let base = CFDataGetBytePtr(pixels) else { return nil }

        let rows = max(strip / (width * 4), 1)
        let count = (height + rows - 1) / rows
        let job = Job(base: base, row: row, width: width, height: height, rows: rows, blueFirst: blueFirst, opaque: opaque, count: count)
        let helpers = min(threads, count, ProcessInfo.processInfo.activeProcessorCount)
        // Whoever is free takes the next strip, so a slow core holds up one strip and not a share of the
        // picture; and with every other core busy the caller does them all.
        DispatchQueue.concurrentPerform(iterations: max(helpers, 1)) { _ in job.work() }
        return withExtendedLifetime(pixels) { job.file(head: head) }
    }

    // MARK: What stands before the pixels

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Everything ImageIO wrote before the pixels of a one-pixel picture, with the real size in place of its
    /// own. Nil when anything in it is not known here: it might be about the one pixel.
    static func head(of small: Data, width: Int, height: Int, opaque: Bool) -> [UInt8]? {
        let bytes = [UInt8](small)
        guard bytes.count > 8, Array(bytes[..<8]) == signature else { return nil }
        var head = signature, at = 8, pixels = false
        while at + 12 <= bytes.count {
            let length = number(bytes, at)
            guard length <= bytes.count - at - 12 else { return nil }
            let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            var body = Array(bytes[(at + 8)..<(at + 8 + length)])
            at += length + 12
            switch type {
            case "IHDR":
                // One pixel, eight bits, red, green and blue with or without alpha, in the usual order of rows.
                guard head.count == 8, body == [0, 0, 0, 1, 0, 0, 0, 1, 8, opaque ? 2 : 6, 0, 0, 0] else { return nil }
                body.replaceSubrange(0..<8, with: big(width) + big(height))
            case "eXIf":
                guard let sized = exif(body, width: width, height: height) else { return nil }
                body = sized
            case "sRGB", "gAMA", "cHRM", "iCCP", "cICP", "pHYs": break
            case "IDAT":
                pixels = true
                continue
            case "IEND": return pixels && head.count > 8 && at == bytes.count ? head : nil
            default: return nil
            }
            guard !pixels else { return nil }
            head += chunk(type, body)
        }
        return nil
    }

    /// The camera notes ImageIO writes hold the picture's size again (tags A002 and A003), which is put right.
    /// Nil unless both are found where they should be, saying 1.
    private static func exif(_ body: [UInt8], width: Int, height: Int) -> [UInt8]? {
        func short(_ at: Int) -> Int { Int(body[at]) << 8 | Int(body[at + 1]) }
        /// The entries of a table: where each starts.
        func entries(_ at: Int) -> [Int]? {
            guard at >= 8, at + 2 <= body.count, at + 2 + short(at) * 12 <= body.count else { return nil }
            return (0..<short(at)).map { at + 2 + $0 * 12 }
        }
        guard body.count > 8, Array(body[..<4]) == [0x4D, 0x4D, 0, 42], let outer = entries(number(body, 4)),
              let link = outer.first(where: { short($0) == 0x8769 }), let inner = entries(number(body, link + 8)) else { return nil }
        var sized = body
        for (tag, size) in [(0xA002, width), (0xA003, height)] {
            guard let entry = inner.first(where: { short($0) == tag }), short(entry + 2) == 4, number(body, entry + 4) == 1, number(body, entry + 8) == 1 else { return nil }
            sized.replaceSubrange((entry + 8)..<(entry + 12), with: big(size))
        }
        return sized
    }

    private static func number(_ bytes: [UInt8], _ at: Int) -> Int {
        Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
    }

    private static func big(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// One part of a PNG: how long, what, the bytes, and their check sum.
    private static func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let named = Array(type.utf8) + body
        return big(body.count) + named + big(Int(crc32_z(0, named, named.count)))
    }

    // MARK: The pixels

    /// What a colour was before a see-through part was multiplied into it, for every pair: at alpha × 256 +
    /// colour. Rounded as ImageIO rounds, and nothing where nothing shows.
    static let plain: [UInt8] = (0..<65536).map { pair in
        let alpha = pair >> 8, colour = pair & 255
        return alpha == 0 ? 0 : UInt8(min((colour * 255 + alpha / 2) / alpha, 255))
    }

    /// One picture being packed, shared by the threads that pack it.
    private final class Job: @unchecked Sendable {
        /// A strip once it is packed: a whole IDAT part of the file, and what the stream's check sum needs.
        struct Strip {
            var bytes: UnsafeMutablePointer<UInt8>?
            var count = 0
            var adler: uLong = 1
            var length = 0
        }

        let base: UnsafePointer<UInt8>
        let row: Int, width: Int, height: Int, rows: Int, count: Int
        let blueFirst: Bool, opaque: Bool
        /// Bytes to a pixel in the file, and to a row of it.
        let channels: Int, line: Int
        /// These change while the threads work, and are touched only with the lock held until all are done.
        private var strips: [Strip]
        private var next = 0
        private var failed = false
        private let lock = NSLock()

        init(base: UnsafePointer<UInt8>, row: Int, width: Int, height: Int, rows: Int, blueFirst: Bool, opaque: Bool, count: Int) {
            self.base = base
            self.row = row
            self.width = width
            self.height = height
            self.rows = rows
            self.count = count
            self.blueFirst = blueFirst
            self.opaque = opaque
            channels = opaque ? 3 : 4
            line = width * channels
            strips = Array(repeating: Strip(), count: count)
        }

        deinit { strips.forEach { free($0.bytes) } }

        private func take() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard !failed, next < count else { return nil }
            next += 1
            return next - 1
        }

        private func give(_ strip: Strip?, _ index: Int) {
            lock.lock()
            defer { lock.unlock() }
            if let strip { strips[index] = strip } else { failed = true }
        }

        /// Packs strips until there are none left.
        func work() {
            // Two rows as they are, two as the filters make them, and a strip of filtered rows.
            let room = (line + 1) * rows
            guard let desk = malloc(line * 4 + room) else { return give(nil, 0) }
            defer { free(desk) }
            let bytes = desk.assumingMemoryBound(to: UInt8.self)
            // zlib remembers where this lies, so it has a place of its own for as long as it is used.
            let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
            stream.initialize(to: z_stream())
            defer { stream.deallocate() }
            // Without a head or an end of its own: the strips are parts of one stream.
            guard deflateInit2_(stream, 1, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return give(nil, 0) }
            defer { deflateEnd(stream) }
            while let index = take() { give(pack(index, stream, rowsAt: bytes, filtered: bytes + line * 4), index) }
        }

        private func pack(_ index: Int, _ stream: UnsafeMutablePointer<z_stream>, rowsAt desk: UnsafeMutablePointer<UInt8>, filtered: UnsafeMutablePointer<UInt8>) -> Strip? {
            let first = index * rows, last = min(first + rows, height)
            var above = desk, here = desk + line
            let sub = desk + line * 2, up = desk + line * 3
            // The row over the strip belongs to another strip; its pixels are read, not its packed bytes.
            if first > 0 { load(first - 1, above) } else { above.update(repeating: 0, count: line) }
            for y in first..<last {
                load(y, here)
                filter(here, above, sub, up, into: filtered + (y - first) * (line + 1))
                swap(&above, &here)
            }

            var strip = Strip()
            strip.length = (line + 1) * (last - first)
            strip.adler = adler32_z(1, filtered, strip.length)
            guard deflateReset(stream) == Z_OK else { return nil }
            // Length and name before, check sum after, the stream's own two bytes and four, and the flush's.
            let room = Int(deflateBound(stream, uLong(strip.length))) + 64
            guard let bytes = malloc(room)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var used = 8
            // The stream's head: deflate, distances of up to 32 KB, packed quickly.
            if index == 0 { (bytes[8], bytes[9], used) = (0x78, 0x01, 10) }
            stream.pointee.next_in = filtered
            stream.pointee.avail_in = UInt32(strip.length)
            stream.pointee.next_out = bytes + used
            stream.pointee.avail_out = UInt32(room - used - 8)
            let end = index == count - 1
            let answer = deflate(stream, end ? Z_FINISH : Z_SYNC_FLUSH)
            guard answer == (end ? Z_STREAM_END : Z_OK), stream.pointee.avail_in == 0, stream.pointee.avail_out > 0 else {
                free(bytes)
                return nil
            }
            used = room - 8 - Int(stream.pointee.avail_out)
            // What was set aside and not used is given back, and none of it is ever read.
            strip.bytes = realloc(bytes, used + 8)?.assumingMemoryBound(to: UInt8.self) ?? bytes
            strip.count = used
            for (at, byte) in "IDAT".utf8.enumerated() { strip.bytes![4 + at] = byte }
            seal(&strip)
            return strip
        }

        /// Writes a strip's length before it and its check sum after it.
        private func seal(_ strip: inout Strip) {
            guard let bytes = strip.bytes else { return }
            for (at, byte) in big(strip.count - 8).enumerated() { bytes[at] = byte }
            for (at, byte) in big(Int(crc32_z(0, bytes + 4, strip.count - 4))).enumerated() { bytes[strip.count + at] = byte }
        }

        /// One row as the file holds it: red first, and colours as they were before the see-through part was
        /// multiplied in. Only the picture's own pixels are read, never what lies between two rows.
        private func load(_ y: Int, _ out: UnsafeMutablePointer<UInt8>) {
            let from = base + y * row
            let red = blueFirst ? 2 : 0, blue = blueFirst ? 0 : 2
            if opaque {
                for x in 0..<width {
                    out[x * 3] = from[x * 4 + red]
                    out[x * 3 + 1] = from[x * 4 + 1]
                    out[x * 3 + 2] = from[x * 4 + blue]
                }
                return
            }
            var solid: UInt8 = 255
            for x in 0..<width { solid &= from[x * 4 + 3] }
            if solid == 255 {
                for x in 0..<width {
                    out[x * 4] = from[x * 4 + red]
                    out[x * 4 + 1] = from[x * 4 + 1]
                    out[x * 4 + 2] = from[x * 4 + blue]
                    out[x * 4 + 3] = 255
                }
                return
            }
            Packer.plain.withUnsafeBufferPointer { plain in
                for x in 0..<width {
                    let alpha = Int(from[x * 4 + 3])
                    out[x * 4] = plain[alpha << 8 | Int(from[x * 4 + red])]
                    out[x * 4 + 1] = plain[alpha << 8 | Int(from[x * 4 + 1])]
                    out[x * 4 + 2] = plain[alpha << 8 | Int(from[x * 4 + blue])]
                    out[x * 4 + 3] = UInt8(alpha)
                }
            }
        }

        /// Writes a row as what it differs by from the pixel before or from the row above, whichever leaves
        /// the smaller numbers, or as it is when neither helps.
        private func filter(_ here: UnsafePointer<UInt8>, _ above: UnsafePointer<UInt8>, _ sub: UnsafeMutablePointer<UInt8>, _ up: UnsafeMutablePointer<UInt8>, into out: UnsafeMutablePointer<UInt8>) {
            var plainly: UInt32 = 0, across: UInt32 = 0, down: UInt32 = 0
            for x in 0..<channels { sub[x] = here[x] }
            for x in channels..<line { sub[x] = here[x] &- here[x - channels] }
            for x in 0..<line { up[x] = here[x] &- above[x] }
            for x in 0..<line { plainly &+= UInt32(Int8(bitPattern: here[x]).magnitude) }
            for x in 0..<line { across &+= UInt32(Int8(bitPattern: sub[x]).magnitude) }
            for x in 0..<line { down &+= UInt32(Int8(bitPattern: up[x]).magnitude) }
            if down <= across, down <= plainly {
                out[0] = 2
                (out + 1).update(from: up, count: line)
            } else if across <= plainly {
                out[0] = 1
                (out + 1).update(from: sub, count: line)
            } else {
                out[0] = 0
                (out + 1).update(from: here, count: line)
            }
        }

        /// The finished file, or nil when a strip could not be packed.
        func file(head: [UInt8]) -> Data? {
            guard !failed, strips.allSatisfy({ $0.bytes != nil }) else { return nil }
            // The check sum of the whole stream, from those of its strips, ends the last one.
            let adler = strips.reduce(uLong(1)) { adler32_combine($0, $1.adler, $1.length) }
            var last = strips[strips.count - 1]
            for (at, byte) in big(Int(adler)).enumerated() { last.bytes![last.count + at] = byte }
            last.count += 4
            seal(&last)
            strips[strips.count - 1] = last

            let tail = chunk("IEND", [])
            let size = head.count + strips.reduce(0) { $0 + $1.count + 4 } + tail.count
            guard let file = malloc(size)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            file.update(from: head, count: head.count)
            var at = head.count
            for index in strips.indices {
                file.advanced(by: at).update(from: strips[index].bytes!, count: strips[index].count + 4)
                at += strips[index].count + 4
                free(strips[index].bytes)
                strips[index].bytes = nil
            }
            file.advanced(by: at).update(from: tail, count: tail.count)
            return Data(bytesNoCopy: file, count: size, deallocator: .free)
        }
    }
}
