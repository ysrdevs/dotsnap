import CoreGraphics
import Foundation
import ImageIO
import zlib

/// Packs a picture as a PNG on several cores, where ImageIO uses one.
///
/// The picture is cut into strips of whole rows. Each strip is filtered and packed by itself and ends on a
/// whole byte, so the strips laid end to end are one ordinary stream, and any reader reads it as any PNG.
/// Everything before the pixels (size, colours, dots per inch) is ImageIO's own, asked for with one pixel of
/// the picture, so a file says what it always said.
///
/// No file leaves here unseen: when it is finished it is taken apart again, and what is in it has to be what
/// CoreGraphics draws for the picture, pixel for pixel (`holds`). A mistake in the packing can so cost time,
/// but not a picture.
///
/// Only pictures laid out the way the screen and `Render` hand them over are packed here: eight bits, four
/// bytes to a pixel, red or blue first, the see-through part multiplied in or not used. For every other
/// picture, and whenever something does not work out, the answer is nil and ImageIO packs it.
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

        let rows = rows(width)
        let cores = min(threads, ProcessInfo.processInfo.activeProcessorCount)
        // Packing and looking over on one core takes longer than ImageIO does.
        guard cores > 1, opaque || plain != nil else { return nil }
        let helpers = min(cores, (height + rows - 1) / rows)
        let job = Job(base: base, row: row, width: width, height: height, rows: rows, blueFirst: blueFirst, opaque: opaque)
        guard let file = withExtendedLifetime(pixels, { job.file(head: head, threads: helpers) }),
              holds(file, image, like: small, threads: helpers) else { return nil }
        return file
    }

    /// How many rows of a picture this wide make a strip.
    private static func rows(_ width: Int) -> Int { max(strip / (width * 4), 1) }

    /// Hands the numbers below `count` out to several threads until there are none left. `work` runs once on
    /// each thread and says whether all it took went well. Whoever is free takes the next number, so a slow
    /// core holds up one strip and not a share of the picture; and with every other core busy the caller does
    /// them all.
    private static func share(_ count: Int, _ threads: Int, _ work: (_ next: () -> Int?) -> Bool) -> Bool {
        let lock = NSLock()
        var taken = 0, well = true
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            let fine = work {
                lock.withLock {
                    guard well, taken < count else { return nil }
                    taken += 1
                    return taken - 1
                }
            }
            if !fine { lock.withLock { well = false } }
        }
        return well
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
    /// colour. Asked of ImageIO once, with a picture that holds every pair, so it rounds as ImageIO does on
    /// this macOS. Nil unless every answer, multiplied in again, gives the colour asked about (or the strongest
    /// there can be under that alpha): see-through pictures are then left to ImageIO.
    static let plain: [UInt8]? = {
        var pairs = [UInt8](repeating: 0, count: 65536 * 4)
        for pair in 0..<65536 {
            for part in 0..<3 { pairs[pair * 4 + part] = UInt8(pair & 255) }
            pairs[pair * 4 + 3] = UInt8(pair >> 8)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(pairs) as CFData),
              let picture = CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1024, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let file = PictureFile.written(picture, "public.png", [:]), let source = CGImageSourceCreateWithData(file as CFData, nil),
              let read = CGImageSourceCreateImageAtIndex(source, 0, nil), read.bitmapInfo.rawValue == CGImageAlphaInfo.last.rawValue,
              read.width == 256, read.height == 256, read.bitsPerPixel == 32, read.bytesPerRow == 1024,
              let answer = read.dataProvider?.data as Data?, answer.count >= pairs.count else { return nil }
        let bytes = [UInt8](answer)
        for pair in 0..<65536 {
            let colour = bytes[pair * 4]
            guard bytes[pair * 4 + 1] == colour, bytes[pair * 4 + 2] == colour, Int(bytes[pair * 4 + 3]) == pair >> 8,
                  (Int(colour) * (pair >> 8) + 127) / 255 == min(pair & 255, pair >> 8), pair > 255 || colour == 0 else { return nil }
        }
        return (0..<65536).map { bytes[$0 * 4] }
    }()

    /// One picture being packed.
    private final class Job {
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
        /// A place for each strip. Only the thread that took a strip touches its place until all are done.
        private let strips: UnsafeMutablePointer<Strip>

        init(base: UnsafePointer<UInt8>, row: Int, width: Int, height: Int, rows: Int, blueFirst: Bool, opaque: Bool) {
            self.base = base
            self.row = row
            self.width = width
            self.height = height
            self.rows = rows
            self.blueFirst = blueFirst
            self.opaque = opaque
            count = (height + rows - 1) / rows
            channels = opaque ? 3 : 4
            line = width * channels
            strips = .allocate(capacity: count)
            strips.initialize(repeating: Strip(), count: count)
        }

        deinit {
            for index in 0..<count { free(strips[index].bytes) }
            strips.deallocate()
        }

        /// Packs strips until there are none left. False when one could not be packed.
        private func work(_ next: () -> Int?) -> Bool {
            // Two rows as they are, two as the filters make them, and a strip of filtered rows.
            guard let desk = malloc(line * 4 + (line + 1) * rows) else { return false }
            defer { free(desk) }
            let bytes = desk.assumingMemoryBound(to: UInt8.self)
            // zlib remembers where this lies, so it has a place of its own for as long as it is used.
            let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
            stream.initialize(to: z_stream())
            defer { stream.deallocate() }
            // Without a head or an end of its own: the strips are parts of one stream.
            guard deflateInit2_(stream, 1, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
            defer { deflateEnd(stream) }
            while let index = next() {
                guard let strip = pack(index, stream, rowsAt: bytes, filtered: bytes + line * 4) else { return false }
                strips[index] = strip
            }
            return true
        }

        private func pack(_ index: Int, _ stream: UnsafeMutablePointer<z_stream>, rowsAt desk: UnsafeMutablePointer<UInt8>, filtered: UnsafeMutablePointer<UInt8>) -> Strip? {
            let first = index * rows, last = min(first + rows, height)
            var above = desk, here = desk + line
            for y in first..<last {
                load(y, here)
                // The first row of a strip is not told by the row over it, so every strip stands alone.
                filter(here, y > first ? above : nil, desk + line * 2, desk + line * 3, into: filtered + (y - first) * (line + 1))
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
            Packer.plain?.withUnsafeBufferPointer { plain in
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
        private func filter(_ here: UnsafePointer<UInt8>, _ above: UnsafePointer<UInt8>?, _ sub: UnsafeMutablePointer<UInt8>, _ up: UnsafeMutablePointer<UInt8>, into out: UnsafeMutablePointer<UInt8>) {
            /// How far the bytes of a row are from nothing, all together.
            func size(_ row: UnsafePointer<UInt8>) -> UInt32 {
                var sum: UInt32 = 0
                for x in 0..<line { sum &+= UInt32(Int8(bitPattern: row[x]).magnitude) }
                return sum
            }
            for x in 0..<channels { sub[x] = here[x] }
            for x in channels..<line { sub[x] = here[x] &- here[x - channels] }
            var (kind, best, least) = (UInt8(0), here, size(here))
            let across = size(sub)
            if across <= least { (kind, best, least) = (1, UnsafePointer(sub), across) }
            if let above {
                for x in 0..<line { up[x] = here[x] &- above[x] }
                if size(up) <= least { (kind, best) = (2, UnsafePointer(up)) }
            }
            out[0] = kind
            (out + 1).update(from: best, count: line)
        }

        /// The finished file, or nil when a strip could not be packed.
        func file(head: [UInt8], threads: Int) -> Data? {
            guard Packer.share(count, threads, work) else { return nil }
            // The check sum of the whole stream, from those of its strips, ends the last one.
            var adler: uLong = 1
            for index in 0..<count { adler = adler32_combine(adler, strips[index].adler, strips[index].length) }
            let last = strips[count - 1]
            for (at, byte) in big(Int(adler)).enumerated() { last.bytes![last.count + at] = byte }
            strips[count - 1].count += 4
            seal(&strips[count - 1])

            let tail = chunk("IEND", [])
            let size = head.count + (0..<count).reduce(0) { $0 + strips[$1].count + 4 } + tail.count
            guard let file = malloc(size)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            file.update(from: head, count: head.count)
            var at = head.count
            for index in 0..<count {
                file.advanced(by: at).update(from: strips[index].bytes!, count: strips[index].count + 4)
                at += strips[index].count + 4
                free(strips[index].bytes)
                strips[index].bytes = nil
            }
            file.advanced(by: at).update(from: tail, count: tail.count)
            return Data(bytesNoCopy: file, count: size, deallocator: .free)
        }
    }

    // MARK: Looking a file over

    /// Whether a finished file is right: every part whole, one stream without a gap, and in it the picture as
    /// CoreGraphics draws it. Nothing is taken over from the packing but how many rows are in a strip.
    static func holds(_ file: Data, _ image: CGImage, like small: Data, threads: Int = most) -> Bool {
        let width = image.width, height = image.height, rows = rows(width), count = (height + rows - 1) / rows
        guard let channels = alike(file, small, width: width, height: height), let space = image.colorSpace else { return false }
        return file.withUnsafeBytes { raw -> Bool in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress, raw.count > 8, raw.prefix(8).elementsEqual(signature) else { return false }
            func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(bytes[at + $1]) } }
            /// Whether a part's check sum is that of its name and bytes.
            func whole(_ at: Int) -> Bool { Int(crc32_z(0, bytes + at + 4, number(at) + 4)) == number(at + 8 + number(at)) }
            // What stands before the pixels is ImageIO's, byte for byte, but for the size. That is there twice,
            // and `alike` has seen it right both times: so as many bytes have to differ as the size takes, no more.
            let model = [UInt8](small), size = zip(big(width) + big(height), big(1) + big(1)).filter { $0 != $1 }.count
            // Where the parts are. The ones with pixels follow each other, and nothing follows the end.
            var at = 8, strips: [Int] = [], ended = false
            while !ended {
                guard at + 12 <= raw.count, at + 12 + number(at) <= raw.count else { return false }
                switch number(at + 4) {
                case 0x4944_4154: strips.append(at)
                case 0x4945_4E44: ended = true
                case let name:
                    let part = at..<(at + 8 + number(at)), sized = name == 0x4948_4452 || name == 0x6558_4966
                    guard strips.isEmpty, part.upperBound <= model.count, part.filter({ bytes[$0] != model[$0] }).count == (sized ? size : 0) else { return false }
                }
                guard strips.last == at || whole(at) else { return false }
                at += 12 + number(at)
            }
            guard at == raw.count, strips.count == count, model.dropFirst(strips[0] + 4).starts(with: "IDAT".utf8),
                  number(strips[0]) > 6, number(strips[count - 1]) > 6, bytes[strips[0] + 8] == 0x78, bytes[strips[0] + 9] == 0x01 else { return false }

            let line = width * channels + 1
            var sums = [uLong](repeating: 1, count: count)
            let fine = sums.withUnsafeMutableBufferPointer { sums in
                share(count, threads) { next in
                    // A strip as the file has it, with room for a byte too many, and as CoreGraphics draws it.
                    guard let held = malloc(line * rows + 1)?.assumingMemoryBound(to: UInt8.self) else { return false }
                    defer { free(held) }
                    guard let context = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                          let drawn = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
                    context.setBlendMode(.copy)
                    context.interpolationQuality = .none
                    let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
                    stream.initialize(to: z_stream())
                    defer { stream.deallocate() }
                    guard inflateInit2_(stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
                    defer { inflateEnd(stream) }
                    while let index = next() {
                        let first = index * rows, tall = min(rows, height - first), last = index == count - 1
                        let length = line * tall, part = strips[index]
                        guard whole(part), inflateReset(stream) == Z_OK else { return false }
                        // The stream's own head and check sum stand before the first strip and after the last.
                        let head = index == 0 ? 2 : 0
                        stream.pointee.next_in = UnsafeMutablePointer(mutating: bytes + part + 8 + head)
                        stream.pointee.avail_in = UInt32(number(part) - head - (last ? 4 : 0))
                        stream.pointee.next_out = held
                        stream.pointee.avail_out = UInt32(length + 1)
                        // Unpacked with nothing known of the strips before it. All but the last have to stop
                        // between two blocks and on a whole byte (128), or the next would not fit on.
                        let answer = inflate(stream, Z_SYNC_FLUSH)
                        guard last ? answer == Z_STREAM_END : answer == Z_OK && stream.pointee.data_type == 128,
                              stream.pointee.avail_in == 0, stream.pointee.avail_out == 1 else { return false }
                        sums[index] = adler32_z(1, held, length)
                        context.clear(CGRect(x: 0, y: 0, width: width, height: rows))
                        context.draw(image, in: CGRect(x: 0, y: rows + first - height, width: width, height: height))
                        guard shows(held, drawn, width: width, rows: tall, channels: channels) else { return false }
                    }
                    return true
                }
            }
            guard fine else { return false }
            var sum: uLong = 1
            for index in 0..<count { sum = adler32_combine(sum, sums[index], line * min(rows, height - index * rows)) }
            return Int(sum) == number(strips[count - 1] + 8 + number(strips[count - 1]) - 4)
        }
    }

    /// Whether ImageIO says of a file what it says of its own one-pixel file, but for the size. How many bytes
    /// there are to a pixel, or nil.
    private static func alike(_ file: Data, _ small: Data, width: Int, height: Int) -> Int? {
        guard let one = CGImageSourceCreateWithData(small as CFData, nil), let all = CGImageSourceCreateWithData(file as CFData, nil),
              CGImageSourceGetStatus(all) == .statusComplete, CGImageSourceGetCount(all) == 1,
              let pixel = CGImageSourceCreateImageAtIndex(one, 0, nil), let picture = CGImageSourceCreateImageAtIndex(all, 0, nil),
              let meant = (CGImageSourceCopyPropertiesAtIndex(one, 0, nil) as NSDictionary?)?.mutableCopy() as? NSMutableDictionary,
              let said = CGImageSourceCopyPropertiesAtIndex(all, 0, nil) as NSDictionary?,
              picture.width == width, picture.height == height, picture.bitmapInfo == pixel.bitmapInfo, picture.bitsPerComponent == 8,
              picture.bitsPerPixel == pixel.bitsPerPixel, picture.colorSpace == pixel.colorSpace, picture.renderingIntent == pixel.renderingIntent else { return nil }
        meant[kCGImagePropertyPixelWidth] = width
        meant[kCGImagePropertyPixelHeight] = height
        if let notes = (meant[kCGImagePropertyExifDictionary] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
            if notes[kCGImagePropertyExifPixelXDimension] != nil { notes[kCGImagePropertyExifPixelXDimension] = width }
            if notes[kCGImagePropertyExifPixelYDimension] != nil { notes[kCGImagePropertyExifPixelYDimension] = height }
            meant[kCGImagePropertyExifDictionary] = notes
        }
        guard said == meant else { return nil }
        return said[kCGImagePropertyHasAlpha] as? Bool == true ? 4 : 3
    }

    /// Undoes the filters of a strip in place, and says whether its rows are the ones drawn. Under a see-through
    /// part the colours have to be the very ones ImageIO would have written.
    private static func shows(_ held: UnsafeMutablePointer<UInt8>, _ drawn: UnsafePointer<UInt8>, width: Int, rows: Int, channels: Int) -> Bool {
        let line = width * channels
        for y in 0..<rows {
            let row = held + y * (line + 1) + 1, want = drawn + y * width * 4
            switch row[-1] {
            case 0: break
            case 1: for x in channels..<line { row[x] &+= row[x - channels] }
            case 2:
                guard y > 0 else { return false }
                let above = row - line - 1
                for x in 0..<line { row[x] &+= above[x] }
            default: return false
            }
            var wrong: UInt8 = 0
            if channels == 3 {
                for x in 0..<width {
                    wrong |= (row[x * 3] ^ want[x * 4]) | (row[x * 3 + 1] ^ want[x * 4 + 1]) | (row[x * 3 + 2] ^ want[x * 4 + 2]) | ~want[x * 4 + 3]
                }
            } else {
                var solid: UInt8 = 255
                for x in 0..<width { solid &= want[x * 4 + 3] }
                if solid == 255 {
                    for x in 0..<line { wrong |= row[x] ^ want[x] }
                } else {
                    guard let plain else { return false }
                    plain.withUnsafeBufferPointer { plain in
                        for x in 0..<width {
                            let alpha = Int(want[x * 4 + 3]) << 8
                            wrong |= row[x * 4] ^ plain[alpha | Int(want[x * 4])]
                            wrong |= row[x * 4 + 1] ^ plain[alpha | Int(want[x * 4 + 1])]
                            wrong |= row[x * 4 + 2] ^ plain[alpha | Int(want[x * 4 + 2])]
                            wrong |= row[x * 4 + 3] ^ want[x * 4 + 3]
                        }
                    }
                }
            }
            guard wrong == 0 else { return false }
        }
        return true
    }
}
