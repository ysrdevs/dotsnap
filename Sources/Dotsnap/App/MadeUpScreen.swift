import AppKit

/// A made-up Mac's screen for pictures and checks: a desktop drawn in code with three windows on it. Nothing
/// of anybody's real screen is in it, and every name, address and number on it is invented.
@MainActor
final class MadeUpScreen: ScreenSource {
    static let screen = ScreenInfo(id: 1, name: "Studio Display", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)

    static let charts = WindowInfo(id: 11, app: "Charts", title: "Orders by month", frame: CGRect(x: 86, y: 84, width: 640, height: 430))
    static let notes = WindowInfo(id: 12, app: "Notes", title: "Trip plan", frame: CGRect(x: 800, y: 120, width: 500, height: 580))
    static let browser = WindowInfo(id: 13, app: "Browser", title: "Lighthouse Bakery", frame: CGRect(x: 330, y: 392, width: 620, height: 420))

    /// A patch of one plain colour inside the Charts window, in screen points: the checks look for it.
    static let patch = CGRect(x: 86 + 36, y: 84 + 76, width: 14, height: 14)
    static let patchColour = RGB(0x30D158)

    /// Where the pointer is said to be. Checks move it.
    var pointerPlace = CGPoint(x: 720, y: 450)
    /// Front first. Checks may reorder or empty it.
    var stack = [browser, notes, charts]
    /// Whether a menu of the app's own is said to be on the screen. Checks let one come and go.
    var ownMenu: () -> Bool = { false }
    /// How many pictures were asked for, so a check can tell when nothing was taken.
    private(set) var grabs = 0
    /// And how many times the list of what is on the screen was.
    private(set) var lists = 0
    /// The screens. Checks may add some, which all show the same.
    var displays = [screen]
    /// The app's own windows that must not be in a picture. Checks open some.
    var hidden: Set<UInt32> = []
    /// Says before a picture is taken whether it fails, for checks.
    var fails: () -> Bool = { false }

    private var desktop: CGImage?
    private var drawn: [UInt32: CGImage] = [:]

    func screens() -> [ScreenInfo] { displays }
    func windows() -> [WindowInfo] { stack }
    func pointer() -> CGPoint { pointerPlace }
    func showsOwnMenu() -> Bool { ownMenu() }

    func grab(_ screen: ScreenInfo) async throws -> CGImage { try await grab(screen, from: ScreenList()) }
    func grab(_ window: WindowInfo) async throws -> CGImage { try await grab(window, from: ScreenList()) }

    func grab(_ screen: ScreenInfo, from list: ScreenList) async throws -> CGImage {
        try await list.picture(ifServes: { $0.serves(screen, screens: displays, hidden: hidden) }, ask: listed) { listed in
            guard listed.displays.contains(screen.id) else { throw CaptureError.noScreen }
            if fails() { throw CaptureError.failed("made up") }
            grabs += 1
            return whole()
        }
    }

    func grab(_ window: WindowInfo, from list: ScreenList) async throws -> CGImage {
        try await list.picture(ifServes: { $0.serves(window, at: stack.first { $0.id == window.id }?.frame, screens: displays) }, ask: listed) { listed in
            // As large as the list says it is, right or wrong.
            guard let frame = listed.windows[window.id] else { throw CaptureError.windowGone }
            if fails() { throw CaptureError.failed("made up") }
            grabs += 1
            var found = window
            found.frame = frame
            return picture(of: found)
        }
    }

    private func listed() async throws -> ScreenList.Listed {
        guard Permission.state == .granted else { throw CaptureError.notAllowed }
        lists += 1
        return ScreenList.Listed(screens: displays, hidden: hidden, displays: Set(displays.map(\.id)), windows: Dictionary(uniqueKeysWithValues: stack.map { ($0.id, $0.frame) }))
    }

    /// The whole screen: wallpaper, menu bar and the windows from the back one forward.
    func whole() -> CGImage {
        if let desktop { return desktop }
        let screen = Self.screen
        let image = Dots.bitmap(size: screen.frame.size, scale: screen.scale) { context in
            Self.wallpaper(context, size: screen.frame.size)
            Self.menuBar(context, width: screen.frame.width)
            for window in stack.reversed() {
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -16 * screen.scale), blur: 30 * screen.scale, color: RGB.black.cg(0.5))
                Render.put(picture(of: window), in: window.frame, context)
                context.restoreGState()
            }
        }!
        desktop = image
        return image
    }

    func picture(of window: WindowInfo) -> CGImage {
        if let made = drawn[window.id], made.width == Int(window.frame.width * Self.screen.scale), made.height == Int(window.frame.height * Self.screen.scale) { return made }
        let size = window.frame.size
        let image = Dots.bitmap(size: size, scale: Self.screen.scale) { context in
            let shape = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 11, cornerHeight: 11, transform: nil)
            context.addPath(shape)
            context.clip()
            switch window.id {
            case Self.charts.id: Self.chartsWindow(context, size: size, title: window.title)
            case Self.notes.id: Self.notesWindow(context, size: size, title: window.title)
            default: Self.browserWindow(context, size: size, title: window.title)
            }
            context.resetClip()
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.25, dy: 0.25), cornerWidth: 11, cornerHeight: 11, transform: nil))
            context.setStrokeColor(RGB.black.cg(0.28))
            context.setLineWidth(0.5)
            context.strokePath()
        }!
        drawn[window.id] = image
        return image
    }

    // MARK: Drawing

    private static func words(_ text: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular, colour: RGB, alpha: Double = 1, centred: Bool = false, trailing: Bool = false, mono: Bool = false, in context: CGContext) {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: colour.ns(alpha)]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: point.x - (centred ? width / 2 : (trailing ? width : 0)), y: point.y)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func fill(_ rect: CGRect, _ colour: RGB, alpha: Double = 1, radius: CGFloat = 0, in context: CGContext) {
        context.setFillColor(colour.cg(alpha))
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil))
            context.fillPath()
        } else {
            context.fill(rect)
        }
    }

    /// Dusk over hills, in dots: the sky runs from deep violet down to a warm edge, a sun of lit dots sets
    /// behind two rows of dark hills.
    static func wallpaper(_ context: CGContext, size: CGSize) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        let sky = [RGB(0x17132E), RGB(0x2B1F52), RGB(0x6A3A7C), RGB(0xC2607A), RGB(0xF2975C)]
        if let gradient = CGGradient(colorsSpace: space, colors: sky.map { $0.cg() } as CFArray, locations: [0, 0.3, 0.58, 0.8, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
        let pitch: CGFloat = 12
        let columns = Int(size.width / pitch), rows = Int(size.height / pitch)
        let sun = CGPoint(x: size.width * 0.63, y: size.height * 0.60)
        let radius: CGFloat = 150
        func ridge(_ x: CGFloat, base: CGFloat, swell: CGFloat, turn: CGFloat, shift: CGFloat) -> CGFloat {
            base - swell * (sin(x / turn + shift) * 0.6 + sin(x / (turn * 0.43) + shift * 2.1) * 0.4)
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let x = CGFloat(column) * pitch + pitch / 2, y = CGFloat(row) * pitch + pitch / 2
                let far = ridge(x, base: size.height * 0.70, swell: 46, turn: 210, shift: 0.6)
                let near = ridge(x, base: size.height * 0.83, swell: 58, turn: 170, shift: 2.4)
                var colour = RGB.white
                var alpha = 0.05
                var dot: CGFloat = 2.2
                let reach = hypot(x - sun.x, y - sun.y)
                if y > near {
                    colour = RGB(0x150F26); alpha = 0.92; dot = 8.6
                } else if y > far {
                    colour = RGB(0x2A1A44); alpha = 0.9; dot = 8.2
                } else if reach < radius {
                    colour = RGB(0xFFD27A).mixed(with: RGB(0xFF8A5C), Double(reach / radius))
                    alpha = 1; dot = 8.6
                } else if reach < radius + 70 {
                    colour = RGB(0xFFC98A); alpha = 0.16 * Double(1 - (reach - radius) / 70) + 0.05; dot = 3.4
                }
                context.setFillColor(colour.cg(alpha))
                context.fillEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
            }
        }
    }

    static func menuBar(_ context: CGContext, width: CGFloat) {
        fill(CGRect(x: 0, y: 0, width: width, height: 25), RGB(0x120E22), alpha: 0.62, in: context)
        fill(CGRect(x: 18, y: 8, width: 9, height: 9), .white, alpha: 0.92, radius: 4.5, in: context)
        var x: CGFloat = 44
        for (index, name) in ["Browser", "File", "Edit", "View", "History", "Window", "Help"].enumerated() {
            words(name, at: CGPoint(x: x, y: 17), size: 13, weight: index == 0 ? .semibold : .regular, colour: .white, alpha: 0.94, in: context)
            x += ceil((name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: index == 0 ? .semibold : .regular)]).width) + 20
        }
        words("Sat 6 Dec  9:41", at: CGPoint(x: width - 18, y: 17), size: 13, colour: .white, alpha: 0.94, trailing: true, in: context)
    }

    /// A window's top: its three buttons and its name.
    private static func titleBar(_ context: CGContext, width: CGFloat, title: String, bar: RGB, ink: RGB) {
        fill(CGRect(x: 0, y: 0, width: width, height: 38), bar, in: context)
        for (index, colour) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            fill(CGRect(x: 14 + CGFloat(index) * 20, y: 13, width: 12, height: 12), RGB(UInt32(colour)), radius: 6, in: context)
        }
        words(title, at: CGPoint(x: width / 2, y: 24), size: 13, weight: .semibold, colour: ink, alpha: 0.86, centred: true, in: context)
    }

    static func chartsWindow(_ context: CGContext, size: CGSize, title: String) {
        fill(CGRect(origin: .zero, size: size), RGB(0xFBFBFD), in: context)
        titleBar(context, width: size.width, title: title, bar: RGB(0xECECF1), ink: RGB(0x1D1D1F))
        fill(CGRect(x: 0, y: 38, width: size.width, height: 0.5), .black, alpha: 0.12, in: context)
        words("Orders by month", at: CGPoint(x: 36, y: 66), size: 17, weight: .semibold, colour: RGB(0x1D1D1F), in: context)
        // The plain patch the checks measure, with its legend.
        fill(CGRect(x: 36, y: 76, width: 14, height: 14), patchColour, in: context)
        words("In the shop", at: CGPoint(x: 58, y: 88), size: 12, colour: RGB(0x55565A), in: context)
        fill(CGRect(x: 146, y: 76, width: 14, height: 14), RGB(0xA98BFF), in: context)
        words("Online", at: CGPoint(x: 168, y: 88), size: 12, colour: RGB(0x55565A), in: context)
        words("1,284 this year", at: CGPoint(x: size.width - 36, y: 66), size: 13, weight: .medium, colour: RGB(0x8E8E93), trailing: true, in: context)
        let plot = CGRect(x: 60, y: 116, width: size.width - 96, height: 250)
        for step in 0...4 {
            let y = plot.maxY - plot.height * CGFloat(step) / 4
            fill(CGRect(x: plot.minX, y: y, width: plot.width, height: 0.5), .black, alpha: 0.1, in: context)
            words("\(step * 50)", at: CGPoint(x: plot.minX - 10, y: y + 4), size: 10.5, colour: RGB(0x8E8E93), trailing: true, in: context)
        }
        let shop: [CGFloat] = [62, 58, 71, 80, 96, 104, 121, 133, 118, 102, 127, 168]
        let online: [CGFloat] = [18, 22, 25, 31, 38, 36, 44, 52, 61, 58, 73, 92]
        let months = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
        let slot = plot.width / CGFloat(shop.count)
        for index in shop.indices {
            let x = plot.minX + CGFloat(index) * slot + slot * 0.18
            let tall = plot.height * shop[index] / 200, small = plot.height * online[index] / 200
            fill(CGRect(x: x, y: plot.maxY - tall, width: slot * 0.3, height: tall), patchColour, radius: 2.5, in: context)
            fill(CGRect(x: x + slot * 0.34, y: plot.maxY - small, width: slot * 0.3, height: small), RGB(0xA98BFF), radius: 2.5, in: context)
            words(months[index], at: CGPoint(x: x + slot * 0.32, y: plot.maxY + 18), size: 10.5, colour: RGB(0x8E8E93), centred: true, in: context)
        }
    }

    static func notesWindow(_ context: CGContext, size: CGSize, title: String) {
        fill(CGRect(origin: .zero, size: size), RGB(0xFFFDF4), in: context)
        titleBar(context, width: size.width, title: title, bar: RGB(0xF6EFD6), ink: RGB(0x3A3320))
        fill(CGRect(x: 0, y: 38, width: size.width, height: 0.5), .black, alpha: 0.1, in: context)
        words("Trip plan", at: CGPoint(x: 34, y: 86), size: 26, weight: .bold, colour: RGB(0x2B2618), in: context)
        words("Three days on the coast, leaving Friday.", at: CGPoint(x: 34, y: 112), size: 13.5, colour: RGB(0x7A705A), in: context)
        let items: [(String, Bool)] = [
            ("Book the ferry for Friday morning", true), ("Charge the camera", true), ("Pack the tent and the stove", true),
            ("Buy maps of the north shore", false), ("Ask Mira to water the plants", false), ("Tide table for Saturday", false),
            ("Lighthouse tour, 14:00", false), ("Bread from the bakery on the way", false),
        ]
        for (index, item) in items.enumerated() {
            let y = 150 + CGFloat(index) * 36
            let box = CGRect(x: 34, y: y, width: 18, height: 18)
            if item.1 {
                fill(box, RGB(0xF2B43C), radius: 9, in: context)
                context.setStrokeColor(RGB.white.cg())
                context.setLineWidth(2)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.move(to: CGPoint(x: box.minX + 5, y: box.midY + 0.5))
                context.addLine(to: CGPoint(x: box.minX + 8, y: box.midY + 3.5))
                context.addLine(to: CGPoint(x: box.minX + 13, y: box.midY - 3))
                context.strokePath()
            } else {
                context.setStrokeColor(RGB(0xC9BF9F).cg())
                context.setLineWidth(1.5)
                context.strokeEllipse(in: box.insetBy(dx: 0.75, dy: 0.75))
            }
            words(item.0, at: CGPoint(x: 64, y: y + 14), size: 15, colour: RGB(0x2B2618), alpha: item.1 ? 0.45 : 1, in: context)
        }
        fill(CGRect(x: 34, y: 452, width: size.width - 68, height: 0.5), .black, alpha: 0.1, in: context)
        words("Budget", at: CGPoint(x: 34, y: 484), size: 15, weight: .semibold, colour: RGB(0x2B2618), in: context)
        for (index, row) in [("Ferry, two ways", "64.00"), ("Camp site, two nights", "38.00"), ("Food", "90.00")].enumerated() {
            let y = 510 + CGFloat(index) * 24
            words(row.0, at: CGPoint(x: 34, y: y), size: 13.5, colour: RGB(0x5A523E), in: context)
            words(row.1, at: CGPoint(x: size.width - 34, y: y), size: 13.5, colour: RGB(0x5A523E), trailing: true, mono: true, in: context)
        }
    }

    /// Where the made-up address and card number sit inside the browser window, in the window's own points:
    /// the parts a picture hides.
    static let secrets = CGRect(x: 180, y: 218, width: 250, height: 62)

    static func browserWindow(_ context: CGContext, size: CGSize, title: String) {
        fill(CGRect(origin: .zero, size: size), RGB(0x1C1C1F), in: context)
        titleBar(context, width: size.width, title: "", bar: RGB(0x2A2A2E), ink: .white)
        fill(CGRect(x: 0, y: 38, width: size.width, height: 38), RGB(0x2A2A2E), in: context)
        fill(CGRect(x: 96, y: 7, width: size.width - 192, height: 24), RGB(0x1C1C1F), radius: 7, in: context)
        words("lighthouse-bakery.example", at: CGPoint(x: size.width / 2, y: 24), size: 12.5, colour: .white, alpha: 0.78, centred: true, in: context)
        for (index, name) in ["Bread", "Cakes", "Orders", "Account"].enumerated() {
            words(name, at: CGPoint(x: 34 + CGFloat(index) * 74, y: 62), size: 13, weight: index == 3 ? .semibold : .regular, colour: .white, alpha: index == 3 ? 1 : 0.6, in: context)
        }
        fill(CGRect(x: 0, y: 76, width: size.width, height: 0.5), .white, alpha: 0.1, in: context)
        words("Your account", at: CGPoint(x: 34, y: 122), size: 24, weight: .bold, colour: .white, in: context)
        words("Lighthouse Bakery, open every day from seven.", at: CGPoint(x: 34, y: 146), size: 13, colour: .white, alpha: 0.55, in: context)
        let card = CGRect(x: 34, y: 170, width: size.width - 68, height: 132)
        fill(card, RGB(0x26262A), radius: 12, in: context)
        let rows = [("Name", "Sam Rivers"), ("Email", "sam.rivers@example.com"), ("Card", "4242 4242 4242 4242"), ("Next order", "Two sourdough loaves, Saturday")]
        for (index, row) in rows.enumerated() {
            let y = card.minY + 30 + CGFloat(index) * 28
            words(row.0, at: CGPoint(x: card.minX + 20, y: y), size: 13, colour: .white, alpha: 0.5, in: context)
            words(row.1, at: CGPoint(x: card.minX + 150, y: y), size: 13, weight: .medium, colour: .white, alpha: 0.95, mono: index == 2, in: context)
        }
        let button = CGRect(x: 34, y: 326, width: 128, height: 34)
        fill(button, RGB(0xF2975C), radius: 17, in: context)
        words("Order again", at: CGPoint(x: button.midX, y: button.midY + 4.5), size: 13, weight: .semibold, colour: RGB(0x231409), centred: true, in: context)
        let quiet = CGRect(x: 174, y: 326, width: 112, height: 34)
        fill(quiet, .white, alpha: 0.1, radius: 17, in: context)
        words("Sign out", at: CGPoint(x: quiet.midX, y: quiet.midY + 4.5), size: 13, weight: .medium, colour: .white, alpha: 0.9, centred: true, in: context)
        words("Order 1042 is baking. Ready at 8:30.", at: CGPoint(x: 34, y: 392), size: 12.5, colour: .white, alpha: 0.5, in: context)
    }
}
