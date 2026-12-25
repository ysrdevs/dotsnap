import AppKit

/// The colours marks are drawn in.
enum Ink: String, CaseIterable, Codable {
    case red, orange, yellow, green, blue, violet, white, black

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var rgb: RGB {
        switch self {
        case .red: return RGB(0xFF453A)
        case .orange: return RGB(0xFF9F0A)
        case .yellow: return RGB(0xFFD60A)
        case .green: return RGB(0x30D158)
        case .blue: return RGB(0x0A84FF)
        case .violet: return RGB(0xA98BFF)
        case .white: return RGB(0xFFFFFF)
        case .black: return RGB(0x141414)
        }
    }

    /// What is written on the colour: dark on the light ones.
    var counter: RGB {
        switch self {
        case .yellow, .white, .orange, .green: return RGB(0x141414)
        default: return RGB(0xFFFFFF)
        }
    }

    /// The colour as a marker pen lays it down: paler, since it darkens what is under it.
    var marker: RGB {
        switch self {
        case .white: return RGB(0xD9D9D9)
        case .black: return RGB(0x8A8A8A)
        default: return rgb.mixed(with: .white, 0.38)
        }
    }
}

/// One thing drawn on a capture. Places are in the picture's own pixels, counted from its top left.
struct Mark: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case arrow, line, box, text, highlight, hide, step
    }

    enum HideStyle: String, Codable, CaseIterable {
        case pixelate, blur

        var title: String { self == .pixelate ? "Pixelate" : "Blur" }
    }

    var id = UUID().uuidString
    var kind: Kind
    /// Where it starts: an arrow's tail, a box's first corner, a text's top left, a step's middle.
    var a: CGPoint
    /// Where it ends: an arrow's head, a box's other corner. Text and steps have no use for it.
    var b: CGPoint
    var ink: Ink = .red
    /// 1, 2 or 3: thin, medium, thick.
    var weight = 2
    var text = ""
    var number = 0
    var style: HideStyle = .pixelate

    /// The rectangle between the two corners, whichever way it was dragged.
    var rect: CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Whether it is made by dragging from one point to another.
    var isDragged: Bool { kind != .text && kind != .step }
    /// Whether it covers a rectangle and not a line.
    var isArea: Bool { kind == .box || kind == .highlight || kind == .hide }
}

/// One capture: where it came from, how big it is, and what has been drawn on it. The picture itself is a file
/// the library keeps beside this.
struct Shot: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var date = Date()
    var mode: CaptureMode
    /// The app whose window it is, or the screen's name.
    var source = ""
    /// The picture's size in pixels, before any cropping.
    var width: Int
    var height: Int
    /// How many pixels a point was on the screen it came from.
    var scale: Double = 2
    var marks: [Mark] = []
    /// The part that is kept, in pixels. Nil is all of it.
    var crop: CGRect?

    var full: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    /// The part that is shown, copied and saved.
    var frame: CGRect { (crop ?? full).intersection(full) }

    var title: String {
        switch mode {
        case .area: return "Area"
        case .window: return source.isEmpty ? "Window" : source
        case .screen: return "Whole screen"
        }
    }

    /// The size as people read it: 1280 × 720.
    var sizeWords: String {
        "\(Int(frame.width)) × \(Int(frame.height))"
    }

    /// The next number a step gets: one more than the highest so far.
    var nextStep: Int {
        (marks.filter { $0.kind == .step }.map(\.number).max() ?? 0) + 1
    }
}

enum ShotWords {
    /// When a capture was taken, the way a list says it: "Today 14:03", "Yesterday 09:12", "3 Dec 18:40".
    @MainActor
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let (time, day) = formatters()
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time.string(from: date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(time.string(from: date))"
        }
        return "\(day.string(from: date)) \(time.string(from: date))"
    }

    /// Making a formatter takes far longer than using one, and a list needs its words again after every change.
    @MainActor private static var made: (time: DateFormatter, day: DateFormatter, locale: Locale, zone: TimeZone)?
    /// How often they were made. For checks.
    @MainActor private(set) static var timesMade = 0
    /// A formatter keeps to the settings it was made under. macOS says when the language, the region or the
    /// 12 or 24 hours are changed, and when the time zone is.
    @MainActor private static let watching: Void = {
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                if Thread.isMainThread { MainActor.assumeIsolated { made = nil } } else { DispatchQueue.main.async { made = nil } }
            }
        }
    }()

    @MainActor private static func formatters() -> (time: DateFormatter, day: DateFormatter) {
        _ = watching
        let locale = Locale.current, zone = NSTimeZone.default
        if let made, made.locale == locale, made.zone == zone { return (made.time, made.day) }
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        let day = DateFormatter()
        day.dateFormat = "d MMM"
        made = (time, day, locale, zone)
        timesMade += 1
        return (time, day)
    }

    /// The name a saved file gets, like macOS's own: "Dotsnap 2026-12-06 at 14.03.22".
    static func fileName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(App.name) \(formatter.string(from: date))"
    }
}
