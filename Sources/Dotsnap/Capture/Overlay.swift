import AppKit

/// What the user chose to capture.
enum Pick: Equatable {
    /// A rectangle of one screen, in points from that screen's top left.
    case area(ScreenInfo, CGRect)
    case window(WindowInfo)
}

/// A window that covers one screen while a capture is chosen. It takes the keyboard without bringing the app
/// to the front, so the app that was in front stays there.
final class OverlayWindow: NSPanel {
    var pinned = false
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        pinned ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Shows every screen still, and lets the user drag out an area or click a window.
@MainActor
final class OverlayController {
    static let shared = OverlayController()

    private(set) var views: [OverlayView] = []
    private var windows: [OverlayWindow] = []
    private var waiting: CheckedContinuation<Pick?, Never>?
    private(set) var mode: CaptureMode = .area

    var isOpen: Bool { !views.isEmpty }

    /// Shows the choosing and waits for its end: a pick, or nil when it was given up.
    func pick(mode: CaptureMode, screens: [(ScreenInfo, CGImage)], windows: [WindowInfo]) async -> Pick? {
        present(mode: mode, screens: screens, windows: windows)
        return await withCheckedContinuation { waiting = $0 }
    }

    func present(mode: CaptureMode, screens: [(ScreenInfo, CGImage)], windows found: [WindowInfo]) {
        close()
        self.mode = mode == .window ? .window : .area
        let offScreen = App.scratchHome != nil
        for (index, entry) in screens.enumerated() {
            let (screen, picture) = entry
            let view = OverlayView(screen: screen, picture: picture, windows: found)
            view.mode = self.mode
            view.onPick = { [weak self] pick in self?.finish(pick) }
            view.onMode = { [weak self] mode in self?.setMode(mode) }
            let window = OverlayWindow(contentRect: CGRect(origin: .zero, size: screen.frame.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = true
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.backgroundColor = .black
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.acceptsMouseMovedEvents = true
            window.contentView = view
            if offScreen {
                window.pinned = true
                window.setFrame(CGRect(origin: CGPoint(x: -40_000 - CGFloat(index) * 8_000, y: -40_000), size: screen.frame.size), display: false)
                window.orderFrontRegardless()
            } else if let real = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen.id }) {
                window.setFrame(real.frame, display: true)
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(view)
            }
            self.windows.append(window)
            views.append(view)
        }
        if !offScreen {
            // The screen the pointer is on takes the keyboard.
            let pointer = Screens.source.pointer()
            if let at = views.firstIndex(where: { $0.screen.frame.contains(pointer) }) {
                self.windows[at].makeKeyAndOrderFront(nil)
                self.windows[at].makeFirstResponder(views[at])
                views[at].pointerMoved(to: CGPoint(x: pointer.x - views[at].screen.frame.minX, y: pointer.y - views[at].screen.frame.minY))
            }
            NSCursor.crosshair.set()
        }
    }

    func setMode(_ mode: CaptureMode) {
        self.mode = mode
        views.forEach { $0.mode = mode }
    }

    /// Gives the capture up.
    func cancel() {
        finish(nil)
    }

    func finish(_ pick: Pick?) {
        guard isOpen || waiting != nil else { return }
        close()
        let waiting = waiting
        self.waiting = nil
        waiting?.resume(returning: pick)
    }

    private func close() {
        windows.forEach { $0.orderOut(nil); $0.contentView = nil }
        windows = []
        views = []
        if App.scratchHome == nil { NSCursor.arrow.set() }
    }
}

/// One screen while a capture is chosen: its still picture, darkened except for what is being chosen, with a
/// magnified view of the pixels under the pointer.
@MainActor
final class OverlayView: FlippedView {
    let screen: ScreenInfo
    let picture: CGImage
    let windows: [WindowInfo]
    var mode: CaptureMode = .area { didSet { if mode != oldValue { modeChanged() } } }
    var onPick: (Pick?) -> Void = { _ in }
    var onMode: (CaptureMode) -> Void = { _ in }

    /// Where a drag began and where the pointer is, in points from the screen's top left.
    private(set) var anchor: CGPoint?
    private(set) var pointer: CGPoint?
    /// The window the pointer is over, in window mode.
    private(set) var hovered: WindowInfo?

    private let frozen = CALayer.plain()
    private let dim = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let dots = CAShapeLayer()
    private let hairAcross = CALayer.plain()
    private let hairDown = CALayer.plain()
    private let tint = CALayer.plain()
    private let loupe = CALayer.plain()
    private let loupePicture = CALayer.plain()
    private let loupeMark = CALayer.plain()
    private let place = DotDisplayLayer()
    private let sizePill = CALayer.plain()
    private let size = DotDisplayLayer()
    private let namePill = CALayer.plain()
    private let name = CATextLayer()
    private let hintPill = CALayer.plain()
    private let hint = CATextLayer()
    private var tracking: NSTrackingArea?

    static let loupeSide: CGFloat = 116
    /// How many points of the screen the magnified view shows across.
    static let loupeSpan: CGFloat = 14.5
    /// The smallest area that counts as chosen: anything less is a slip of the hand.
    static let least: CGFloat = 4

    init(screen: ScreenInfo, picture: CGImage, windows: [WindowInfo]) {
        self.screen = screen
        self.picture = picture
        self.windows = windows
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        frozen.contents = picture
        frozen.contentsGravity = .resize
        dim.fillRule = .evenOdd
        dim.fillColor = RGB.black.cg(0.42)
        dim.actions = ["path": NSNull()]
        edge.fillColor = nil
        edge.strokeColor = RGB.black.cg(0.55)
        edge.lineWidth = 3
        edge.actions = ["path": NSNull()]
        dots.fillColor = nil
        dots.lineWidth = 2
        dots.lineCap = .round
        dots.lineDashPattern = [0.01, 5]
        dots.actions = ["path": NSNull()]
        hairAcross.backgroundColor = RGB.white.cg(0.4)
        hairDown.backgroundColor = RGB.white.cg(0.4)
        tint.borderWidth = 2
        tint.cornerRadius = 10
        loupe.cornerRadius = 14
        loupe.masksToBounds = true
        loupe.borderWidth = 1
        loupe.borderColor = RGB.white.cg(0.3)
        loupe.backgroundColor = Look.well.cg()
        loupePicture.magnificationFilter = .nearest
        loupePicture.contentsGravity = .resize
        loupeMark.borderWidth = 1
        loupeMark.borderColor = RGB.white.cg(0.95)
        loupe.addSublayer(loupePicture)
        loupe.addSublayer(loupeMark)
        place.columns = 53
        place.unlit = nil
        place.lit = RGB.white
        place.align = .centre
        let placeBand = CALayer.plain()
        placeBand.backgroundColor = Look.well.cg(0.88)
        placeBand.name = "band"
        loupe.addSublayer(placeBand)
        loupe.addSublayer(place)
        for pill in [sizePill, namePill, hintPill] {
            pill.backgroundColor = Look.well.cg(0.9)
            pill.cornerRadius = 9
            pill.borderWidth = 1
            pill.borderColor = RGB.white.cg(0.14)
        }
        size.unlit = nil
        size.pitch = 2
        for text in [name, hint] {
            text.fontSize = 12
            text.font = Look.font(12, .medium)
            text.foregroundColor = Look.text.cg()
            text.alignmentMode = .center
            text.truncationMode = .end
            text.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        }
        for part in [frozen, dim, tint, edge, dots, hairAcross, hairDown, sizePill, size, namePill, name, hintPill, hint, loupe] as [CALayer] {
            layer?.addSublayer(part)
        }
        modeChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// What is chosen so far, in points from the screen's top left.
    var selection: CGRect? {
        guard let anchor, let pointer else { return nil }
        let rect = CGRect(x: min(anchor.x, pointer.x), y: min(anchor.y, pointer.y), width: abs(pointer.x - anchor.x), height: abs(pointer.y - anchor.y))
        return rect.intersection(bounds)
    }

    /// The words under the choice: its size in the pixels the capture will have.
    static func sizeWords(_ rect: CGRect, scale: CGFloat) -> String {
        let pixels = Trim.pixelRect(rect, scale: scale)
        return "\(Int(pixels.width)) × \(Int(pixels.height))"
    }

    var hintWords: String {
        mode == .window ? "Click a window  ·  Space for an area  ·  Esc to cancel" : "Drag over an area  ·  Space for a window  ·  Esc to cancel"
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .cursorUpdate, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    private func modeChanged() {
        anchor = nil
        hovered = nil
        if mode == .window, let pointer { hovered = window(at: pointer) }
        refresh()
    }

    /// The front window under a point of this screen.
    func window(at point: CGPoint) -> WindowInfo? {
        let global = CGPoint(x: point.x + screen.frame.minX, y: point.y + screen.frame.minY)
        return windows.first { $0.frame.contains(global) }
    }

    // MARK: What the pointer does. The mouse calls these, and so do the checks.

    func pointerMoved(to point: CGPoint) {
        pointer = clamp(point)
        if mode == .window { hovered = window(at: point) }
        refresh()
    }

    func begin(at point: CGPoint) {
        pointer = clamp(point)
        if mode == .area { anchor = pointer }
        refresh()
    }

    func drag(to point: CGPoint) {
        pointer = clamp(point)
        refresh()
    }

    func release() {
        if mode == .window {
            if let hovered { onPick(.window(hovered)) }
            return
        }
        guard let chosen = selection, chosen.width >= Self.least, chosen.height >= Self.least else {
            anchor = nil
            refresh()
            return
        }
        onPick(.area(screen, chosen))
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if mode == .window { pointerMoved(to: point) }
        begin(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        release()
    }

    override func rightMouseDown(with event: NSEvent) {
        onPick(nil)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onPick(nil)
        case 49: onMode(mode == .window ? .area : .window)
        default: break
        }
    }

    // MARK: Drawing

    private func refresh() {
        let scale = Look.fixedScale ?? window?.backingScaleFactor ?? screen.scale
        let accent = Look.accent
        let whole = CGPath(rect: bounds, transform: nil)
        withoutAnimation {
            frozen.frame = bounds
            dim.frame = bounds
            edge.frame = bounds
            dots.frame = bounds
            dots.strokeColor = accent.cg()
            hintPill.isHidden = false

            let hole = CGMutablePath()
            hole.addRect(bounds)
            var outline: CGPath?
            var chosen: CGRect?
            if mode == .area, let selection, anchor != nil {
                chosen = selection
                hole.addRect(selection)
                outline = CGPath(rect: selection, transform: nil)
            } else if mode == .window, let hovered {
                let frame = hovered.frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
                chosen = frame
                hole.addPath(CGPath(roundedRect: frame, cornerWidth: 10, cornerHeight: 10, transform: nil))
                outline = CGPath(roundedRect: frame, cornerWidth: 10, cornerHeight: 10, transform: nil)
            }
            dim.path = chosen == nil ? whole : hole
            dim.fillColor = RGB.black.cg(chosen == nil ? 0.28 : 0.5)
            edge.path = outline
            dots.path = outline

            // A window that is pointed at is washed with the lit colour.
            tint.isHidden = !(mode == .window && hovered != nil)
            if let chosen, mode == .window {
                tint.frame = chosen
                tint.backgroundColor = accent.cg(0.2)
                tint.borderColor = accent.cg(0)
            }

            // The two hairlines through the pointer, until a drag starts.
            let aiming = mode == .area && anchor == nil && pointer != nil
            hairAcross.isHidden = !aiming
            hairDown.isHidden = !aiming
            if let pointer, aiming {
                hairAcross.frame = CGRect(x: 0, y: pointer.y.rounded() - 0.5, width: bounds.width, height: 1)
                hairDown.frame = CGRect(x: pointer.x.rounded() - 0.5, y: 0, width: 1, height: bounds.height)
            }

            // The size of what is chosen, under its bottom right corner, or above it where there is no room.
            let sized = mode == .area && anchor != nil && chosen != nil
            sizePill.isHidden = !sized
            size.isHidden = !sized
            if let chosen, sized {
                let words = Self.sizeWords(chosen, scale: screen.scale)
                size.columns = DotFont.columns(words)
                size.lit = Look.text
                size.contentsScale = scale
                size.set(words)
                let pill = CGSize(width: size.size.width + 20, height: size.size.height + 12)
                var origin = CGPoint(x: chosen.maxX - pill.width, y: chosen.maxY + 8)
                if origin.y + pill.height > bounds.height - 8 { origin.y = chosen.maxY - pill.height - 8 }
                origin.x = min(max(origin.x, 8), bounds.width - pill.width - 8)
                sizePill.frame = CGRect(origin: origin, size: pill)
                size.frame = CGRect(x: origin.x + 10, y: origin.y + 6, width: size.size.width, height: size.size.height)
            }

            // The name of the window pointed at.
            let named = mode == .window && hovered != nil
            namePill.isHidden = !named
            name.isHidden = !named
            if let hovered, let chosen, named {
                let words = hovered.title.isEmpty || hovered.title == hovered.app ? hovered.app : "\(hovered.app)  ·  \(hovered.title)"
                let width = min(ceil((words as NSString).size(withAttributes: [.font: Look.font(12, .medium)]).width) + 24, 420)
                var origin = CGPoint(x: chosen.midX - width / 2, y: chosen.minY + 14)
                origin.x = min(max(origin.x, 8), bounds.width - width - 8)
                origin.y = min(max(origin.y, 32), bounds.height - 40)
                namePill.frame = CGRect(x: origin.x, y: origin.y, width: width, height: 26)
                name.string = words
                name.contentsScale = scale
                name.frame = CGRect(x: origin.x + 8, y: origin.y + 5, width: width - 16, height: 16)
            }

            // What to do, at the foot of the screen.
            let words = hintWords
            let width = ceil((words as NSString).size(withAttributes: [.font: Look.font(12, .medium)]).width) + 28
            hintPill.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - 58, width: width, height: 28)
            hint.string = words
            hint.contentsScale = scale
            hint.frame = CGRect(x: hintPill.frame.minX + 10, y: hintPill.frame.minY + 6, width: width - 20, height: 16)

            // The pixels under the pointer, enlarged, with the place in pixels under them.
            loupe.isHidden = !(mode == .area && pointer != nil)
            if let pointer, mode == .area {
                let side = Self.loupeSide
                var origin = CGPoint(x: pointer.x + 22, y: pointer.y + 22)
                if origin.x + side > bounds.width - 8 { origin.x = pointer.x - 22 - side }
                if origin.y + side > bounds.height - 8 { origin.y = pointer.y - 22 - side }
                loupe.frame = CGRect(origin: origin, size: CGSize(width: side, height: side))
                // A whole, odd number of pixels across, so one pixel sits exactly in the middle.
                var pixels = Int((Self.loupeSpan * screen.scale).rounded())
                if pixels % 2 == 0 { pixels += 1 }
                let centre = CGPoint(x: (pointer.x * screen.scale).rounded(.down), y: (pointer.y * screen.scale).rounded(.down))
                let source = CGRect(x: centre.x - CGFloat(pixels / 2), y: centre.y - CGFloat(pixels / 2), width: CGFloat(pixels), height: CGFloat(pixels))
                let inside = source.intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
                let cell = side / CGFloat(pixels)
                loupePicture.contents = picture.cropping(to: inside)
                loupePicture.frame = CGRect(x: (inside.minX - source.minX) * cell, y: (inside.minY - source.minY) * cell, width: inside.width * cell, height: inside.height * cell)
                loupeMark.frame = CGRect(x: CGFloat(pixels / 2) * cell, y: CGFloat(pixels / 2) * cell, width: cell, height: cell).insetBy(dx: -0.5, dy: -0.5)
                let words = "\(Int(centre.x)) \(Int(centre.y))"
                place.contentsScale = scale
                place.columns = Int((side - 12) / place.pitch)
                place.set(words)
                let band = loupe.sublayers?.first { $0.name == "band" }
                band?.frame = CGRect(x: 0, y: side - 24, width: side, height: 24)
                place.frame = CGRect(x: 6, y: side - 19, width: place.size.width, height: place.size.height)
            }
        }
    }
}
