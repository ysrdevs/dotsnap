import AppKit

/// A menu item that runs a block.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true, key: String = "", _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        isEnabled = enabled
        state = checked ? .on : .off
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError() }

    /// Does what choosing the item does. Also for checks.
    @objc func fire() { run() }
}

extension NSMenuItem {
    /// A line of a menu that only says something.
    static func heading(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

/// A button with a word on it, in the accent.
final class PillButton: NSView {
    var action: (() -> Void)?
    var title: String { didSet { redraw() } }
    private let label = CATextLayer()
    private var hovering = false { didSet { redraw() } }
    private var pressed = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 26

    init(_ title: String, action: (() -> Void)? = nil) {
        self.title = title
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        label.alignmentMode = .center
        label.fontSize = 12
        label.font = Look.font(12, .semibold)
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(label)
        setAccessibilityRole(.button)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The width the word needs.
    var fitting: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: Look.font(12, .semibold)]).width) + 28
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            label.contentsScale = dotScale
            label.frame = CGRect(x: 0, y: (bounds.height - 15) / 2 - 0.5, width: bounds.width, height: 15)
        }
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
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }

    private func redraw() {
        setAccessibilityLabel(title)
        withoutAnimation {
            label.string = title
            label.foregroundColor = RGB(0x101113).cg()
            layer?.backgroundColor = Look.accent.mixed(with: pressed ? .black : .white, pressed ? 0.12 : (hovering ? 0.14 : 0)).cg()
        }
    }
}
