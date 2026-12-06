import AppKit

/// A plain colour triple, cheap to mix.
struct RGB: Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xff) / 255
        g = Double((hex >> 8) & 0xff) / 255
        b = Double(hex & 0xff) / 255
    }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        let k = min(max(t, 0), 1)
        return RGB(r: r + (other.r - r) * k, g: g + (other.g - g) * k, b: b + (other.b - b) * k)
    }

    func cg(_ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    func ns(_ alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static let white = RGB(0xFFFFFF)
    static let black = RGB(0x000000)
}

/// The colour the dots are lit in.
enum Accent: String, CaseIterable, Identifiable {
    case violet, amber, blue, pink, mint, white

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pink: return "Pink"
        case .amber: return "Amber"
        case .blue: return "Blue"
        case .mint: return "Mint"
        case .violet: return "Violet"
        case .white: return "White"
        }
    }

    var rgb: RGB {
        switch self {
        case .pink: return RGB(0xF4609F)
        case .amber: return RGB(0xFFB02E)
        case .blue: return RGB(0x4C9BFF)
        case .mint: return RGB(0x3DDBB4)
        case .violet: return RGB(0xA98BFF)
        case .white: return RGB(0xD8DCE2)
        }
    }
}

/// The look every part of the app is drawn from. All lengths are in points.
enum Look {
    // Surfaces
    static let card = RGB(0x191A1C)
    static let cardTop = RGB(0x1F2023)
    static let well = RGB(0x101113)
    static let button = RGB(0x28292B)
    static let buttonHover = RGB(0x38393D)
    static let tile = RGB(0x232427)

    // Text
    static let text = RGB(0xF2F3F5)
    static let label = RGB(0xE6E7E9)
    static let secondary = RGB(0x8E9093)
    static let tertiary = RGB(0x6B6D70)
    static let red = RGB(0xE5484D)

    // Geometry
    static let cardRadius: CGFloat = 16
    static let inset: CGFloat = 14
    /// Dots of the small displays: two points apart, so a dot is a whole pixel on any screen.
    static let displayPitch: CGFloat = 2

    /// The colour in use.
    static var accent: RGB { Preferences.shared.accent.rgb }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    /// Debug: DOTSNAP_SCALE=2 fixes how many pixels a point is, so a picture comes out the same on any screen.
    static let fixedScale: CGFloat? = App.environment["DOTSNAP_SCALE"].flatMap(Double.init).map { CGFloat($0) }
    /// Debug: DOTSNAP_STILL=1 stops all motion, so a picture shows the settled state.
    static let still = App.environment["DOTSNAP_STILL"] == "1"
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Runs `body` with implicit layer animations off, for changes that should simply be there.
func withoutAnimation(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

extension NSView {
    /// How many pixels a point is where this view is shown.
    var dotScale: CGFloat {
        if let fixed = Look.fixedScale { return fixed }
        return window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }
}

extension CALayer {
    /// A layer that changes at once, with no fade of its own.
    static func plain() -> CALayer {
        let layer = CALayer()
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "hidden": NSNull()]
        return layer
    }
}
