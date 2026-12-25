import AppKit

/// The `core` checks of what a capture is on the clipboard.
extension CoreSelfTest {
    /// The TIFF on the clipboard, which is written past the app's memory: the same file macOS makes, or macOS's own.
    static func clipboardTiff() {
        let folder = App.home.appendingPathComponent("Tiff", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        /// A picture of noise, laid out the way it is asked for. No two rows are alike.
        func noise(_ width: Int, _ height: Int, _ info: UInt32, _ space: CFString? = CGColorSpace.sRGB, spare: Int = 0) -> CGImage {
            let row = width * 4 + spare
            // Where the see-through part of a pixel lies: in front in two of the orders, last in the others.
            let place = [CGImageAlphaInfo.premultipliedFirst.rawValue, CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue].contains(info) ? 0 : 3
            var bytes = [UInt8](repeating: 0, count: row * height), seed: UInt32 = 77
            for at in stride(from: 0, to: bytes.count - 3, by: 4) {
                seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                let alpha = seed >> 24 < 90 ? 255 : seed >> 24
                for i in 0..<4 { bytes[at + i] = i == place ? UInt8(alpha) : UInt8((seed >> (UInt32(i) * 5) & 255) * alpha / 255) }
            }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                           space: space.flatMap { CGColorSpace(name: $0) } ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                           provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        }
        func ours(_ image: CGImage, _ scale: Double = 2) -> Data? { Tiff.mapped(image, in: folder) { PictureFile.tiffByMacOS($0, scale: scale) } }
        func same(_ image: CGImage, _ scale: Double = 2) -> Bool {
            guard let made = ours(image, scale) else { return false }
            return made == PictureFile.tiffByMacOS(image, scale: scale)
        }
        let little = CGBitmapInfo.byteOrder32Little.rawValue
        let orders: [(String, UInt32)] = [
            ("blue first", CGImageAlphaInfo.premultipliedFirst.rawValue | little), ("red first", CGImageAlphaInfo.premultipliedLast.rawValue),
            ("blue first, nothing clear", CGImageAlphaInfo.noneSkipFirst.rawValue | little), ("red first, nothing clear", CGImageAlphaInfo.noneSkipLast.rawValue),
            ("see-through part in front", CGImageAlphaInfo.premultipliedFirst.rawValue), ("back to front", CGImageAlphaInfo.premultipliedLast.rawValue | little),
        ]
        for (words, info) in orders {
            SelfTest.check(same(noise(803, 601, info)), "the clipboard's TIFF of a picture with \(words) is to the byte the one macOS makes")
        }
        let screen = orders[0].1, drawn = orders[1].1
        SelfTest.check([CGColorSpace.displayP3, CGColorSpace.adobeRGB1998, nil].allSatisfy { same(noise(640, 700, screen, $0)) }, "with the colour profile of the screen it was taken on, or none")
        SelfTest.check([1, 1.5, 2, 3].allSatisfy { same(noise(640, 700, drawn), $0) }, "and the dots per inch of its scale")
        let sizes = [(600, 600), (613, 613), (5120, 80), (9001, 47), (33, 11_000), (2047, 1025)]
        SelfTest.check(sizes.allSatisfy { size in [screen, orders[2].1].allSatisfy { same(noise(size.0, size.1, $0)) } }, "at any size, wide, narrow or odd")
        let tall = noise(5, 70_000, screen)
        SelfTest.check(ours(tall) == nil && PictureFile.tiff(tall, scale: 2) == PictureFile.tiffByMacOS(tall, scale: 2), "one that is taller than macOS counts in the short way is left to macOS")
        let large = noise(1400, 1000, screen, spare: 256)
        SelfTest.check(same(large) && large.cropping(to: CGRect(x: 301, y: 203, width: 777, height: 555)).map { same($0) } == true, "also cut out of a larger one, or with room between its rows")

        // Read back by everything an app reads a clipboard with.
        if let made = ours(large), let source = CGImageSourceCreateWithData(made as CFData, nil), let read = CGImageSourceCreateImageAtIndex(source, 0, nil),
           let rep = NSBitmapImageRep(data: made), let shown = NSImage(data: made), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            SelfTest.check(read.bytes() == large.bytes() && rep.cgImage?.bytes() == large.bytes(), "read back it is the picture, pixel for pixel")
            SelfTest.check(CGImageSourceGetCount(source) == 1 && facts[kCGImagePropertyDPIWidth] as? Double == 144 && read.bitsPerComponent == 8 && read.colorSpace?.name == CGColorSpace.sRGB
                && rep.hasAlpha && shown.size == CGSize(width: 700, height: 500), "one picture, eight bits, at the size it had on screen, with its colours and what is clear")
        } else {
            SelfTest.check(false, "the TIFF can be read back")
        }

        // Nothing of it can be found, and nothing stays.
        func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"] }
        var seen: [String] = [], writes = 0
        let watched = Tiff.mapped(large, in: folder, write: { seen += names(); writes += 1; return pwrite($0, $1, $2, $3) }) { PictureFile.tiffByMacOS($0, scale: 2) }
        SelfTest.check(watched != nil && writes > 2 && seen.isEmpty && names().isEmpty, "the file it is kept in has no name, not even while it is written")

        // Whatever does not work out leaves it to macOS.
        let theirs = PictureFile.tiffByMacOS(large, scale: 2)
        for full in [0, 1, 3, writes - 1] {
            var left = full
            let made = Tiff.mapped(large, in: folder, write: { file, bytes, count, at in left -= 1; return left < 0 ? -1 : pwrite(file, bytes, count, at) }) { PictureFile.tiffByMacOS($0, scale: 2) }
            SelfTest.check(made == nil && names().isEmpty, "a disk that is full after \(full) pieces: no half a file is handed out")
        }
        let bits = Tiff.mapped(large, in: folder, write: { pwrite($0, $1, min($2, 70_001), $3) }) { PictureFile.tiffByMacOS($0, scale: 2) }
        SelfTest.check(bits == theirs, "a disk that takes a little at a time gets all of it")
        SelfTest.check(Tiff.mapped(large, in: folder.appendingPathComponent("gone")) { PictureFile.tiffByMacOS($0, scale: 2) } == nil, "with no folder for it nothing is written")
        func answered(_ change: @escaping (inout Data) -> Void) -> Data? {
            Tiff.mapped(large, in: folder) { PictureFile.tiffByMacOS($0, scale: 2).map { var data = Data($0); change(&data); return data } }
        }
        SelfTest.check(answered { _ in } == theirs && answered { $0[8] ^= 1 } == nil && answered { $0.removeLast() } == nil && answered { $0.append(0) } == nil && answered { $0 = Data() } == nil && answered { $0[0] = 0x49 } == nil,
              "if macOS wrote the first rows differently, or said something else about them, its own file is taken")
        // Every byte of the page about the picture, changed: the file is still a whole one, or there is none.
        if let top = large.cropping(to: CGRect(x: 0, y: 0, width: 1400, height: 48)), let small = PictureFile.tiffByMacOS(top, scale: 2).map({ [UInt8]($0) }) {
            let old = 8 + 48 * 5600, now = Tiff.page(from: small, few: 48, height: 1000, line: 5600)
            SelfTest.check(now != nil && theirs?.suffix(now!.count) == Data(now!), "the page about the picture is the one macOS writes for all of it")
            let fine = (old..<min(old + 240, small.count)).allSatisfy { at in
                [0x01, 0x80, 0xFF].allSatisfy { bit in
                    var changed = small
                    changed[at] ^= UInt8(bit)
                    return Tiff.page(from: changed, few: 48, height: 1000, line: 5600).map { $0.count == now?.count } ?? true
                }
            }
            SelfTest.check(fine, "a page that is damaged is turned down or stays a page")
        }

        // Pictures that are not of the plain kind.
        func bitmap(_ bits: Int, _ space: CGColorSpace, _ info: UInt32) -> CGImage? {
            let context = CGContext(data: nil, width: 700, height: 700, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info)
            context?.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 0.5))
            context?.fill(CGRect(x: 20, y: 30, width: 400, height: 500))
            return context?.makeImage()
        }
        let packed = PictureFile.data(noise(700, 700, drawn), format: .png, scale: 2).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let others = [bitmap(16, CGColorSpace(name: CGColorSpace.sRGB)!, CGImageAlphaInfo.premultipliedLast.rawValue), bitmap(8, CGColorSpaceCreateDeviceGray(), CGImageAlphaInfo.none.rawValue), packed]
        SelfTest.check(others.allSatisfy { $0 != nil && ours($0!) == nil && PictureFile.tiff($0!, scale: 2) == PictureFile.tiffByMacOS($0!, scale: 2) }, "a picture of any other kind is written by macOS as it always was")
        SelfTest.check(ours(noise(300, 200, drawn)) == nil && PictureFile.tiff(noise(300, 200, drawn), scale: 2) == PictureFile.tiffByMacOS(noise(300, 200, drawn), scale: 2), "and so is a small one")

        // What it is for: a whole screen on the clipboard is not in the app's memory, and copying leaves nothing behind.
        let whole = noise(5120, 2880, screen), start = footprint()
        var held = (0..<3).compactMap { _ in autoreleasepool { PictureFile.tiff(whole, scale: 2) } }
        let holding = footprint() - start
        SelfTest.check(held.count == 3 && held.allSatisfy { $0.count > 58_000_000 } && holding < 40, "three whole screens as TIFF, 177 MB, weigh \(Int(holding)) MB")
        held = []
        for _ in 0..<5 { autoreleasepool { _ = PictureFile.tiff(whole, scale: 2) } }
        SelfTest.check(footprint() - start < 40, "and five more made and let go leave \(Int(footprint() - start)) MB")

        // On the clipboard itself, whatever becomes of the capture.
        let library = Library.shared
        var shot = library.add(large, mode: .area, source: "Test", scale: 2)
        shot.marks = [Mark(kind: .hide, a: CGPoint(x: 100, y: 100), b: CGPoint(x: 600, y: 500), ink: .red, weight: 2)]
        library.update(shot)
        let wanted = library.rendered(shot.id).flatMap { PictureFile.tiffByMacOS($0, scale: 2) }
        SelfTest.check(Clipboard.copy(shot.id) && wanted != nil && Clipboard.board.pasteboardItems?.first?.types == [.png, .tiff], "a copy is one picture, as PNG and as TIFF")
        library.remove(shot.id)
        library.flush()
        // Asked for under its name, the clipboard answers as it answers another app.
        SelfTest.check(NSPasteboard(name: Clipboard.board.name).data(forType: .tiff) == wanted, "with the capture deleted it still has the TIFF, with the hidden part hidden")
    }

    /// What macOS counts as the app's memory, in MB.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_000_000
    }
}
