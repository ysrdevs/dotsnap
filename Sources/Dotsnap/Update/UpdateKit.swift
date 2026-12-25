import AppKit

/// Small things the update window is drawn with.
extension Look {
    /// The dark well a panel's contents sit in.
    static let tray = RGB(0x101113)
    static let trayRadius: CGFloat = 11
}

enum Words {
    static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = bytes < 1000 ? [.useBytes] : [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: bytes)
    }
}

extension Dots {
    /// Where the dots of a field go: as many whole dots as fit, centred.
    struct FieldLayout {
        let columns: Int
        let rows: Int
        let pitch: CGFloat
        private let left: CGFloat
        private let top: CGFloat

        init(size: CGSize, pitch: CGFloat) {
            self.pitch = pitch
            columns = max(Int(size.width / pitch), 1)
            rows = max(Int(size.height / pitch), 1)
            left = ((size.width - CGFloat(columns) * pitch) / 2).rounded()
            top = ((size.height - CGFloat(rows) * pitch) / 2).rounded()
        }

        /// The part of the field that has dots.
        var frame: CGRect { CGRect(x: left, y: top, width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch) }

        func origin(column: Int, row: Int, diameter: CGFloat) -> CGPoint {
            let offset = (pitch - diameter) / 2
            return CGPoint(x: left + CGFloat(column) * pitch + offset, y: top + CGFloat(row) * pitch + offset)
        }
    }

    /// A field of dots filling `size`, every one in `color`. Used as a picture and as a mask.
    static func field(size: CGSize, pitch: CGFloat, scale: CGFloat, color: CGColor) -> CGImage? {
        let diameter = diameter(pitch: pitch, scale: scale)
        let layout = FieldLayout(size: size, pitch: pitch)
        return bitmap(size: size, scale: scale) { context in
            context.setFillColor(color)
            for row in 0..<layout.rows {
                for column in 0..<layout.columns {
                    let point = layout.origin(column: column, row: row, diameter: diameter)
                    dot(context, x: point.x, y: point.y, diameter: diameter, scale: scale)
                }
            }
        }
    }

    /// A picture set in the middle of a field: the rows of `glyph` ("#" lit) in `color`.
    static func glyph(_ glyph: [String], size: CGSize, pitch: CGFloat, scale: CGFloat, color: CGColor) -> CGImage? {
        let diameter = diameter(pitch: pitch, scale: scale)
        let layout = FieldLayout(size: size, pitch: pitch)
        let left = (layout.columns - (glyph.map(\.count).max() ?? 0)) / 2
        let top = (layout.rows - glyph.count) / 2
        return bitmap(size: size, scale: scale) { context in
            context.setFillColor(color)
            for (row, line) in glyph.enumerated() {
                for (column, mark) in line.enumerated() where mark == "#" {
                    let point = layout.origin(column: left + column, row: top + row, diameter: diameter)
                    dot(context, x: point.x, y: point.y, diameter: diameter, scale: scale)
                }
            }
        }
    }

    /// An arrow coming down into a tray: something new arriving.
    static let dropGlyph = [
        "....##....",
        "....##....",
        "....##....",
        "....##....",
        ".########.",
        "..######..",
        "...####...",
        "....##....",
        "..........",
        "#........#",
        "#........#",
        "##########",
    ]
}
