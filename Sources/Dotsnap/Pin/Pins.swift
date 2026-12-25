import AppKit
import IOSurface

/// A window with no frame of its own that floats above the others and stays where it is put.
final class FloatingPanel: NSPanel {
    var pinned = false
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        pinned ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    static func make(size: CGSize) -> FloatingPanel {
        let panel = FloatingPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        return panel
    }
}

/// A capture kept in view: a picture with nothing around it that floats above every window, to be dragged
/// about, made larger or smaller, and closed.
@MainActor
final class PinView: FlippedView {
    let id: String
    let picture: CGImage
    /// The picture's size in points at full size.
    let natural: CGSize
    /// The picture is clear at its corners, as a window with its shadow is: it floats as it is, with no rim.
    let seeThrough: Bool
    var onClose: () -> Void = {}
    var onMenu: (NSEvent) -> Void = { _ in }
    var onOpen: () -> Void = {}
    var onZoom: (CGFloat) -> Void = { _ in }

    private let image = CALayer.plain()
    /// The colours the layer's picture was made for.
    private var shown: CGColorSpace?
    let close = RoundButton(symbol: "xmark", help: "Close")
    private var hovering = false { didSet { refresh() } }
    private var tracking: NSTrackingArea?

    init(id: String, picture: CGImage, scale: CGFloat) {
        self.id = id
        self.picture = picture
        natural = CGSize(width: CGFloat(picture.width) / scale, height: CGFloat(picture.height) / scale)
        seeThrough = (picture.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1))?.pixel(0, 0)?.a ?? 255) < 250
        super.init(frame: CGRect(origin: .zero, size: natural))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        image.contentsGravity = .resize
        layer?.addSublayer(image)
        close.pointSize = 8
        close.action = { [weak self] in self?.onClose() }
        addSubview(close)
        setAccessibilityLabel("Pinned capture")
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Hands the layer the picture as it looks in the colours of the window it is in.
    func show() {
        let space = window?.colorSpace?.cgColorSpace
        guard image.contents == nil || space != shown else { return }
        shown = space
        withoutAnimation { image.contents = space.flatMap { Self.turned(picture, into: $0) } ?? picture }
    }

    /// For checks: what the layer was handed.
    var handed: Any? { image.contents }

    /// The window is on a screen with other colours, or its screen was given others.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // Until it is first shown the window is still being placed, and may yet end up on another screen.
        if image.contents != nil { show() }
    }

    /// The longest side of a picture that is turned here: every graphics chip takes one this long in one piece.
    nonisolated static let longest = 8192

    /// A picture turned into the colours of a screen, in memory the window server reads where it is.
    ///
    /// Core Animation does this to every `CGImage` it is handed, on the main thread and one core. Here it is
    /// done by the same drawing, a strip to a core, and comes out the same to the byte. The surface has to hold
    /// the screen's own colours: one in the picture's, left to the graphics chip to turn, looks different when
    /// the pin is any size but its own. Nil where there is nothing to turn or it cannot be done: then the layer
    /// is handed the picture itself.
    nonisolated static func turned(_ picture: CGImage, into space: CGColorSpace) -> IOSurface? {
        let width = picture.width, height = picture.height
        guard space != picture.colorSpace, space.model == .rgb, max(width, height) <= longest, let tag = space.copyPropertyList(),
              let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32RGBA])
        else { return nil }
        // Which colours it holds: without this it would be taken for whatever a screen it is moved to has.
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, tag)
        guard surface.lock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: [], seed: nil) }
        let count = min(ProcessInfo.processInfo.activeProcessorCount, (height + 63) / 64)
        // All strips are made ready before one is drawn, so that there is never a picture with one missing.
        let strips = (0..<count).compactMap { index -> (context: CGContext, part: CGImage)? in
            let top = height * index / count, rows = height * (index + 1) / count - top
            guard let part = picture.cropping(to: CGRect(x: 0, y: top, width: width, height: rows)),
                  let context = CGContext(data: surface.baseAddress + top * surface.bytesPerRow, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            return (context, part)
        }
        guard strips.count == count else { return nil }
        // Each strip is one core's alone.
        nonisolated(unsafe) let ready = strips
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let (context, part) = ready[index]
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
            context.flush()
        }
        return surface
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        withoutAnimation { image.frame = bounds }
        close.frame = CGRect(x: 6, y: 6, width: 20, height: 20)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// Debug: shows the picture as it looks with the pointer on it.
    func setHovering(_ on: Bool) { hovering = on }

    private func refresh() {
        close.isHidden = !hovering
        withoutAnimation {
            layer?.borderWidth = seeThrough && !hovering ? 0 : 1
            layer?.borderColor = hovering ? Look.accent.cg(0.9) : RGB.white.cg(0.18)
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onOpen(); return }
        if event.modifierFlags.contains(.control) { onMenu(event); return }
        window?.performDrag(with: event)
    }

    override func rightMouseDown(with event: NSEvent) { onMenu(event) }

    /// Scrolling makes the picture larger or smaller.
    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        onZoom(1 + max(min(event.scrollingDeltaY, 20), -20) * (event.hasPreciseScrollingDeltas ? 0.004 : 0.03))
    }

    override func magnify(with event: NSEvent) {
        onZoom(1 + event.magnification)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose() } else { super.keyDown(with: event) }
    }
}

/// The pictures that are pinned.
@MainActor
final class PinController {
    static let shared = PinController()

    struct Pin {
        let view: PinView
        let window: FloatingPanel
        var zoom: CGFloat
    }

    private(set) var pins: [Pin] = []
    static let smallest: CGFloat = 0.2
    static let largest: CGFloat = 4

    /// The window numbers of the pins, so a capture of the screen can leave them in.
    var windowNumbers: Set<UInt32> { Set(pins.compactMap(\.window.screenNumber)) }

    /// Pins a capture as it now looks, where the pointer's screen has room for it.
    @discardableResult
    func pin(_ id: String, at origin: CGPoint? = nil) -> PinView? {
        guard let shot = Library.shared.shot(id), let picture = Library.shared.rendered(id) else { return nil }
        let view = PinView(id: id, picture: picture, scale: CGFloat(shot.scale))
        let offScreen = App.scratchHome != nil
        var zoom: CGFloat = 1
        // A whole screen pinned at full size would cover the screen: it starts at a size that leaves room.
        if let room = NSScreen.main?.visibleFrame.size, !offScreen {
            zoom = min(1, room.width * 0.6 / view.natural.width, room.height * 0.6 / view.natural.height)
        } else if offScreen {
            zoom = min(1, 720 / view.natural.width, 480 / view.natural.height)
        }
        let size = CGSize(width: (view.natural.width * zoom).rounded(), height: (view.natural.height * zoom).rounded())
        let window = FloatingPanel.make(size: size)
        // A picture that brings its own shadow gets no second one.
        window.hasShadow = !view.seeThrough
        window.contentView = view
        view.frame = CGRect(origin: .zero, size: size)
        if offScreen {
            window.pinned = true
            window.setFrameOrigin(CGPoint(x: -50_000 - CGFloat(pins.count) * 3_000, y: -50_000))
        } else if let origin {
            window.setFrameOrigin(origin)
        } else if let screen = NSScreen.main?.visibleFrame {
            let step = CGFloat(pins.count % 6) * 26
            window.setFrameOrigin(CGPoint(x: screen.midX - size.width / 2 + step, y: screen.midY - size.height / 2 - step))
        }
        view.onClose = { [weak self, weak view] in if let view { self?.close(view) } }
        view.onOpen = { MainWindow.shared.edit(id) }
        view.onZoom = { [weak self, weak view] factor in if let view { self?.zoom(view, by: factor) } }
        view.onMenu = { [weak self, weak view] event in
            guard let self, let view else { return }
            NSMenu.popUpContextMenu(self.menu(for: view), with: event, for: view)
        }
        pins.append(Pin(view: view, window: window, zoom: zoom))
        view.show()
        window.orderFrontRegardless()
        return view
    }

    func menu(for view: PinView) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let id = view.id
        let known = Library.shared.shot(id) != nil
        menu.addItem(ActionItem("Copy") { Clipboard.copy(view.picture, scale: Double(CGFloat(view.picture.width) / max(view.natural.width, 1))) })
        menu.addItem(ActionItem("Save", enabled: known) { _ = Exporter.save(id) })
        menu.addItem(ActionItem("Open in Dotsnap", enabled: known) { MainWindow.shared.edit(id) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Full Size") { [weak self] in self?.zoom(view, to: 1) })
        menu.addItem(ActionItem("Half Size") { [weak self] in self?.zoom(view, to: 0.5) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Close") { [weak self] in self?.close(view) })
        menu.addItem(ActionItem("Close All Pins", enabled: pins.count > 1) { [weak self] in self?.closeAll() })
        return menu
    }

    func zoom(_ view: PinView, by factor: CGFloat) {
        guard let pin = pins.first(where: { $0.view === view }) else { return }
        zoom(view, to: pin.zoom * factor)
    }

    /// Sets a pin's size, about its middle.
    func zoom(_ view: PinView, to wanted: CGFloat) {
        guard let at = pins.firstIndex(where: { $0.view === view }) else { return }
        let zoom = min(max(wanted, Self.smallest), Self.largest)
        pins[at].zoom = zoom
        let window = pins[at].window
        let size = CGSize(width: max((view.natural.width * zoom).rounded(), 24), height: max((view.natural.height * zoom).rounded(), 24))
        let old = window.frame
        window.setFrame(CGRect(x: old.midX - size.width / 2, y: old.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }

    func close(_ view: PinView) {
        guard let at = pins.firstIndex(where: { $0.view === view }) else { return }
        let pin = pins.remove(at: at)
        pin.window.orderOut(nil)
        pin.window.contentView = nil
    }

    func closeAll() {
        pins.map(\.view).forEach(close)
    }
}

/// A new capture shown small in the corner of the screen for a few seconds: click it to draw on it, drag it
/// into another app, or use one of its buttons.
@MainActor
final class CornerCard: FlippedView {
    let id: String
    private let plate = CALayer.plain()
    private let image = CALayer.plain()
    private let shade = CALayer.plain()
    let copy = RoundButton(symbol: "doc.on.doc.fill", help: "Copy")
    let save = RoundButton(symbol: "arrow.down.to.line", help: "Save")
    let pin = RoundButton(symbol: "pin.fill", help: "Pin")
    let close = RoundButton(symbol: "xmark", help: "Close")
    private let word = DotDisplayView(columns: 41, pitch: 2, align: .centre)
    var onOpen: () -> Void = {}
    var onClose: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    var onDrag: (NSEvent) -> Void = { _ in }
    private var hovering = false { didSet { refresh(); onHover(hovering) } }
    private var tracking: NSTrackingArea?
    private var down: CGPoint?

    static let padding: CGFloat = 8
    static let longest: CGFloat = 232
    static let tallest: CGFloat = 150

    /// The card's size for a picture: the picture fitted into a small box, with a rim around it.
    static func size(for picture: CGImage) -> CGSize {
        let width = CGFloat(picture.width), height = CGFloat(picture.height)
        let factor = min(longest / width, tallest / height)
        return CGSize(width: max((width * factor).rounded(), 132) + padding * 2, height: max((height * factor).rounded(), 76) + padding * 2)
    }

    init(id: String, picture: CGImage) {
        self.id = id
        super.init(frame: CGRect(origin: .zero, size: Self.size(for: picture)))
        wantsLayer = true
        plate.backgroundColor = Look.cardTop.cg()
        plate.cornerRadius = 14
        plate.borderWidth = 1
        plate.borderColor = RGB.white.cg(0.14)
        image.contents = picture
        image.contentsGravity = .resizeAspect
        image.cornerRadius = 7
        image.masksToBounds = true
        image.backgroundColor = Look.well.cg()
        shade.backgroundColor = RGB.black.cg(0.55)
        shade.cornerRadius = 7
        for part in [plate, image, shade] { layer?.addSublayer(part) }
        word.display.unlit = nil
        for button in [copy, save, pin, close] {
            button.pointSize = 10
            addSubview(button)
        }
        close.pointSize = 8
        addSubview(word)
        copy.action = { [weak self] in
            guard let self else { return }
            self.say(Clipboard.copy(self.id) ? "COPIED" : "NOT COPIED")
        }
        save.action = { [weak self] in
            guard let self else { return }
            if case .success = Exporter.save(self.id) { self.say("SAVED") } else { self.say("NOT SAVED") }
        }
        pin.action = { [weak self] in
            guard let self else { return }
            PinController.shared.pin(self.id)
            self.onClose()
        }
        close.action = { [weak self] in self?.onClose() }
        setAccessibilityLabel("New capture")
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Debug: shows the card as it looks with the pointer on it.
    func setHovering(_ on: Bool) { hovering = on }

    private(set) var said = ""

    func say(_ text: String) {
        said = text
        word.set(text, lit: Look.accent)
        refresh()
    }

    private func refresh() {
        let lit = hovering || !said.isEmpty
        withoutAnimation { shade.isHidden = !lit }
        for button in [copy, save, pin] { button.isHidden = !hovering || !said.isEmpty }
        close.isHidden = !hovering
        word.isHidden = said.isEmpty
    }

    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: Self.padding, dy: Self.padding)
        withoutAnimation {
            plate.frame = bounds
            image.frame = inner
            image.contentsScale = dotScale
            shade.frame = inner
        }
        let side: CGFloat = 30, gap: CGFloat = 10
        let width = side * 3 + gap * 2
        for (index, button) in [copy, save, pin].enumerated() {
            button.frame = CGRect(x: (bounds.midX - width / 2 + CGFloat(index) * (side + gap)).rounded(), y: (bounds.midY - side / 2).rounded(), width: side, height: side)
        }
        close.frame = CGRect(x: inner.minX + 5, y: inner.minY + 5, width: 18, height: 18)
        let size = word.display.size
        word.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let from = down else { return }
        let now = convert(event.locationInWindow, from: nil)
        guard hypot(now.x - from.x, now.y - from.y) > 4 else { return }
        down = nil
        onDrag(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        onOpen()
    }
}

/// Shows the newest capture in the corner and puts it away again.
@MainActor
final class CardController {
    static let shared = CardController()

    private(set) var view: CornerCard?
    private var window: FloatingPanel?
    private var timer: Timer?
    /// How long the card stays when nothing touches it.
    static let stay: TimeInterval = 6

    func show(_ shot: Shot, on screen: ScreenInfo? = nil) {
        dismiss()
        guard let picture = Library.shared.thumb(shot.id) else { return }
        let view = CornerCard(id: shot.id, picture: picture)
        let window = FloatingPanel.make(size: view.frame.size)
        window.isMovableByWindowBackground = false
        window.level = .statusBar
        window.contentView = view
        let offScreen = App.scratchHome != nil
        if offScreen {
            window.pinned = true
            window.setFrameOrigin(CGPoint(x: -60_000, y: -60_000))
        } else {
            let real = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen?.id } ?? NSScreen.main
            if let visible = real?.visibleFrame {
                window.setFrameOrigin(CGPoint(x: visible.maxX - view.frame.width - 20, y: visible.minY + 20))
            }
        }
        view.onOpen = { [weak self] in
            self?.dismiss()
            MainWindow.shared.edit(shot.id)
        }
        view.onClose = { [weak self] in self?.dismiss() }
        view.onHover = { [weak self] over in
            // The card waits for as long as the pointer is on it.
            if over { self?.timer?.invalidate() } else { self?.startTimer() }
        }
        view.onDrag = { [weak view] event in
            guard let view else { return }
            DragSource.shared.begin(shot.id, from: view, frame: view.bounds.insetBy(dx: CornerCard.padding, dy: CornerCard.padding), event: event)
        }
        self.view = view
        self.window = window
        if !offScreen, !Look.still {
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                window.animator().alphaValue = 1
            }
        } else {
            window.orderFrontRegardless()
        }
        startTimer()
    }

    private func startTimer() {
        timer?.invalidate()
        guard !Look.still else { return }
        let timer = Timer(timeInterval: Self.stay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var isShowing: Bool { view != nil }
    /// The card's window number, so a capture of the screen leaves it out.
    var windowNumber: UInt32? { window?.screenNumber }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        view = nil
    }
}
