import AppKit

extension Notification.Name {
    /// Posted when the lit colour changes, so everything drawn in it is drawn again.
    static let lookChanged = Notification.Name("DotsnapLookChanged")
}

/// A view that counts from its top left, like a page.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

enum Make {
    /// A line of plain text that is not for typing in.
    static func label(_ text: String = "", size: CGFloat = 12, weight: NSFont.Weight = .regular, color: RGB = Look.label) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = Look.font(size, weight)
        field.textColor = color.ns()
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isSelectable = false
        return field
    }

    /// Shows a menu just under a view.
    static func popUp(_ items: [NSMenuItem], under view: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach { menu.addItem($0) }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
    }
}

/// A quiet button that shows what is chosen and opens a menu of the other choices.
final class MenuButton: NSView {
    var action: ((MenuButton) -> Void)?
    var title: String { didSet { if title != oldValue { redraw() } } }
    var isEnabled = true { didSet { redraw() } }
    /// Whether the two small arrows that say "there is a menu here" are shown.
    var arrows = true { didSet { redraw() } }
    private let label = CATextLayer()
    private let glyph = CALayer.plain()
    private var hovering = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 24

    init(_ title: String, action: ((MenuButton) -> Void)? = nil) {
        self.title = title
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 7
        label.fontSize = 12
        label.font = Look.font(12, .medium)
        label.truncationMode = .end
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glyph.contentsGravity = .center
        layer?.addSublayer(label)
        layer?.addSublayer(glyph)
        setAccessibilityRole(.popUpButton)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The width the words need.
    var fitting: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: Look.font(12, .medium)]).width) + (arrows ? 34 : 20)
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            label.contentsScale = dotScale
            label.frame = CGRect(x: 10, y: (bounds.height - 15) / 2 - 0.5, width: bounds.width - (arrows ? 28 : 20), height: 15)
            glyph.frame = CGRect(x: bounds.width - 20, y: 0, width: 14, height: bounds.height)
        }
        redraw()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        action?(self)
        hovering = false
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        action?(self)
        return true
    }

    private func redraw() {
        setAccessibilityLabel(title)
        withoutAnimation {
            label.string = title
            label.foregroundColor = (isEnabled ? Look.label : Look.tertiary).cg()
            layer?.backgroundColor = (hovering && isEnabled ? Look.buttonHover : Look.button).cg()
            glyph.isHidden = !arrows
            glyph.contentsScale = dotScale
            glyph.contents = NSImage.symbol("chevron.up.chevron.down", pointSize: 8, weight: .bold, color: Look.secondary.ns(), scale: dotScale)
        }
    }
}

/// A small display of lit dots as a view.
final class DotDisplayView: NSView {
    let display = DotDisplayLayer()

    init(columns: Int, pitch: CGFloat = Look.displayPitch, align: Dots.Align = .left) {
        super.init(frame: .zero)
        wantsLayer = true
        display.columns = columns
        display.pitch = pitch
        display.align = align
        layer?.addSublayer(display)
        setFrameSize(display.size)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.display.redraw() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        withoutAnimation {
            display.contentsScale = dotScale
            display.frame = CGRect(origin: .zero, size: display.size)
        }
        display.redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    func set(_ text: String, lit: RGB? = nil) {
        if let lit, display.lit != lit { display.lit = lit }
        display.set(text)
    }
}

/// A switch: a short track with a knob, lit in the accent when on.
final class DotSwitch: NSView {
    var onChange: ((Bool) -> Void)?
    var isOn: Bool { didSet { if isOn != oldValue { redraw(animated: true) } } }
    var isEnabled = true { didSet { redraw(animated: false) } }
    private let track = CALayer()
    private let knob = CALayer()

    static let size = CGSize(width: 34, height: 20)

    init(_ on: Bool = false, help: String = "", onChange: ((Bool) -> Void)? = nil) {
        isOn = on
        self.onChange = onChange
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(knob)
        track.cornerRadius = Self.size.height / 2
        knob.cornerRadius = 8
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(help)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw(animated: false) }
        }
        redraw(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { Self.size }

    private var held = false

    override func mouseDown(with event: NSEvent) { held = true }

    /// What the switch shows has changed by itself: a click that began before that was meant for something
    /// else, and does nothing.
    func letGo() { held = false }

    override func mouseUp(with event: NSEvent) {
        guard held else { return }
        held = false
        guard isEnabled, bounds.insetBy(dx: -6, dy: -6).contains(convert(event.locationInWindow, from: nil)) else { return }
        press()
    }

    /// Does what a click does. Also for checks.
    func press() {
        guard isEnabled else { return }
        isOn.toggle()
        onChange?(isOn)
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    private func redraw(animated: Bool) {
        setAccessibilityValue(isOn ? "on" : "off")
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated && !Look.still ? 0.16 : 0)
        CATransaction.setDisableActions(!animated || Look.still)
        track.frame = CGRect(origin: .zero, size: Self.size)
        track.backgroundColor = (isOn ? Look.accent : Look.buttonHover).cg(isEnabled ? 1 : 0.4)
        knob.frame = CGRect(x: isOn ? Self.size.width - 18 : 2, y: 2, width: 16, height: 16)
        knob.backgroundColor = (isOn ? RGB(0x101113) : Look.secondary).cg()
        CATransaction.commit()
    }
}

/// A quiet button with a word on it, and a symbol before the word when given.
final class QuietButton: NSView {
    var action: (() -> Void)?
    var title: String { didSet { if title != oldValue { redraw(); invalidateIntrinsicContentSize() } } }
    var symbol: String? { didSet { redraw() } }
    var isEnabled = true { didSet { redraw() } }
    private let label = CATextLayer()
    private let glyph = CALayer.plain()
    private var hovering = false { didSet { redraw() } }
    private var pressed = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 26

    init(_ title: String, symbol: String? = nil, help: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.symbol = symbol
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 8
        label.fontSize = 12
        label.font = Look.font(12, .medium)
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glyph.contentsGravity = .center
        layer?.addSublayer(label)
        layer?.addSublayer(glyph)
        toolTip = help
        setAccessibilityRole(.button)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The width the word and the symbol need.
    var fitting: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: Look.font(12, .medium)]).width) + (symbol == nil ? 22 : 42)
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            let left: CGFloat = symbol == nil ? 11 : 31
            label.contentsScale = dotScale
            label.frame = CGRect(x: left, y: (bounds.height - 15) / 2 - 0.5, width: bounds.width - left - 8, height: 15)
            glyph.frame = CGRect(x: 9, y: 0, width: 18, height: bounds.height)
        }
        redraw()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { pressed = true } }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let was = pressed
        pressed = false
        if inside, was, isEnabled { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        action?()
        return true
    }

    private func redraw() {
        setAccessibilityLabel(title)
        let ink = isEnabled ? Look.label : Look.tertiary
        withoutAnimation {
            label.string = title
            label.foregroundColor = ink.cg()
            layer?.backgroundColor = (pressed ? Look.buttonHover.mixed(with: .white, 0.08) : hovering && isEnabled ? Look.buttonHover : Look.button).cg()
            glyph.isHidden = symbol == nil
            if let symbol {
                glyph.contentsScale = dotScale
                glyph.contents = NSImage.symbol(symbol, pointSize: 11, weight: .semibold, color: (isEnabled ? Look.secondary.mixed(with: .white, hovering ? 0.5 : 0.2) : Look.tertiary).ns(), scale: dotScale)
            }
        }
    }
}

/// A card: the rounded panel a group of settings or a tool bar sits on.
class CardView: FlippedView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.cardTop.cg()
        layer?.cornerRadius = Look.cardRadius
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.07)
    }

    required init?(coder: NSCoder) { fatalError() }
}
