import AppKit

/// What the About window says, and where its buttons lead.
enum About {
    /// Who makes the app, as the licence names them.
    static let developer = "ysrdevs"
    /// The year the app first came out, for the copyright line.
    static let year = 2026
    static let summary = "Screenshots you can mark up and pin. Point at things with an arrow, hide what nobody should read, number the steps, or keep a picture on top of your other windows."
    static let privacy = "Pictures stay on this Mac. There is no account and no analytics: the only thing \(App.name) asks the network is which version is the newest."

    static let site = URL(string: "https://dotsnap.app")!
    static var source: URL { URL(string: "https://github.com/\(App.repository)")! }
    static var licence: URL { source.appendingPathComponent("blob/main/LICENSE") }

    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    /// "Version 1.1 (3)": the version, and the build in brackets as a Mac app gives it.
    static var version: String { "Version \(App.version) (\(build))" }

    static var copyright: String { "© \(year) \(developer)" }

    /// The oldest macOS the app runs on, as its Info.plist says: "14.0" there is "macOS 14" here.
    static var requires: String {
        var oldest = Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String ?? "14.0"
        while oldest.hasSuffix(".0") { oldest.removeLast(2) }
        return "macOS \(oldest) or later, Apple silicon"
    }

    /// An address as it is said: no "https://" in front.
    static func spoken(_ url: URL) -> String {
        (url.host ?? "") + url.path
    }

    /// The lines of the list, top to bottom.
    static var details: [(name: String, value: String)] {
        [
            ("Developer", developer),
            ("Licence", "MIT, free and open source"),
            ("Requires", requires),
            ("Website", spoken(site)),
            ("Source", spoken(source)),
        ]
    }

    /// Opens an address in the browser. A check puts its own here, so that nothing is opened by one.
    @MainActor static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
}

/// Shows and puts away the About window. The window exists only while it is open.
@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    static let shared = AboutWindowController()

    private(set) var window: AboutWindow?
    private(set) var view: AboutView?

    var isOpen: Bool { window?.isVisible ?? false }

    override init() {
        super.init()
        // The dots are lit in another colour: an open window takes it up.
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.view?.render() }
        }
    }

    func show() {
        if window == nil {
            let view = AboutView()
            view.close = { [weak self] in self?.window?.performClose(nil) }
            let size = CGSize(width: AboutView.width, height: view.fittingHeight)
            view.frame = CGRect(origin: .zero, size: size)
            let window = AboutWindow(size: size)
            window.contentView = view
            window.initialFirstResponder = view
            window.delegate = self
            if MainWindow.offScreen {
                // In a scratch home nothing comes up in front of anyone: a picture is taken from the view.
                window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            } else {
                window.center()
            }
            self.window = window
            self.view = view
        }
        view?.render()
        if MainWindow.offScreen {
            window?.orderFrontRegardless()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        window?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Nothing in it is worth keeping: the next time it is asked for, it is made again.
        guard let closing = window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === closing, !closing.isVisible else { return }
            closing.delegate = nil
            closing.contentView = nil
            self.window = nil
            self.view = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The lit colour may have been changed since the window was drawn.
        view?.render()
    }
}

/// The About window: a card with no title bar that can still take the keyboard, so Return and Escape put it away.
final class AboutWindow: NSWindow {
    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        title = "About \(App.name)"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// A window without a title bar has no close button for this to press, so it closes itself.
    override func performClose(_ sender: Any?) {
        close()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, press(key: event.keyCode, modifiers: event.modifierFlags) { return }
        super.sendEvent(event)
    }

    /// Return, Enter and Escape put the window away, and so does ⌘W. True when the key was one of them.
    @discardableResult
    func press(key: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let held = modifiers.intersection([.command, .control, .option])
        guard (held.isEmpty && [36, 76, 53].contains(key)) || (held == .command && key == 13) else { return false }
        performClose(nil)
        return true
    }
}

/// What the About window shows: the app's icon, name and version, what it is for, who makes it, what it
/// needs, and where it lives.
final class AboutView: NSView {
    static let width: CGFloat = 440
    static let headerHeight: CGFloat = 40
    /// The left and right edges everything in the card keeps to.
    static let margin: CGFloat = 16
    static let iconSide: CGFloat = 64
    static let rowHeight: CGFloat = 30

    var close: () -> Void = {}

    private let card = CAGradientLayer()
    private let edge = CAGradientLayer()
    private let edgeMask = CAShapeLayer()
    private let display = DotDisplayLayer()
    private let closeButton = RoundButton(symbol: "xmark", help: "Close")
    private let icon = NSImageView()
    let title = NSTextField(labelWithString: App.name)
    let caption = NSTextField(labelWithString: "")
    let summary = NSTextField(wrappingLabelWithString: About.summary)
    private let tray = FlippedView()
    private(set) var names: [NSTextField] = []
    private(set) var values: [NSTextField] = []
    private var lines: [CALayer] = []
    let privacy = NSTextField(wrappingLabelWithString: About.privacy)
    let copyright = NSTextField(labelWithString: "")
    private(set) var links: [UpdateButton] = []
    private(set) var done: UpdateButton!

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 400))
        wantsLayer = true
        layer?.cornerRadius = Look.cardRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        card.colors = [Look.cardTop.cg(), Look.card.cg()]
        layer?.addSublayer(card)
        // The same hairline as the main window: brighter at the top, as light falls on an edge.
        edge.colors = [RGB.white.cg(0.16), RGB.white.cg(0.05)]
        edgeMask.fillColor = nil
        edgeMask.strokeColor = NSColor.white.cgColor
        edgeMask.lineWidth = 1
        edge.mask = edgeMask
        layer?.addSublayer(edge)
        display.columns = 61
        layer?.addSublayer(display)
        for layer in [card, edge] { layer.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()] }

        closeButton.action = { [weak self] in self?.close() }
        addSubview(closeButton)

        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        addSubview(icon)

        title.font = Look.font(20, .semibold)
        title.textColor = Look.text.ns()
        caption.font = Look.font(12.5)
        caption.textColor = Look.secondary.ns()
        // The version can be copied out, for a report of something gone wrong.
        caption.isSelectable = true
        summary.font = Look.font(12.5)
        summary.textColor = Look.label.ns()
        summary.isSelectable = false
        privacy.font = Look.font(12)
        privacy.textColor = Look.secondary.ns()
        privacy.isSelectable = false
        copyright.font = Look.font(11.5)
        copyright.textColor = Look.tertiary.ns()
        for field in [title, caption, summary, privacy, copyright] { addSubview(field) }

        tray.wantsLayer = true
        tray.layer?.backgroundColor = Look.tray.cg()
        tray.layer?.cornerRadius = Look.trayRadius
        tray.layer?.cornerCurve = .continuous
        tray.layer?.masksToBounds = true
        addSubview(tray)
        let details = About.details
        for (index, detail) in details.enumerated() {
            let name = NSTextField(labelWithString: detail.name)
            name.font = Look.font(12.5)
            name.textColor = Look.secondary.ns()
            let value = NSTextField(labelWithString: detail.value)
            value.font = Look.font(12.5, .medium)
            value.textColor = Look.label.ns()
            value.alignment = .right
            value.lineBreakMode = .byTruncatingMiddle
            value.isSelectable = true
            tray.addSubview(name)
            tray.addSubview(value)
            names.append(name)
            values.append(value)
            if index < details.count - 1 {
                let line = CALayer.plain()
                line.backgroundColor = RGB.white.cg(0.06)
                tray.layer?.addSublayer(line)
                lines.append(line)
            }
        }

        links = [
            UpdateButton("Website", help: About.spoken(About.site)) { About.open(About.site) },
            UpdateButton("Source Code", help: About.spoken(About.source)) { About.open(About.source) },
            UpdateButton("Licence", help: "The MIT licence, as the source has it") { About.open(About.licence) },
        ]
        done = UpdateButton("OK", kind: .primary) { [weak self] in self?.close() }
        for button in links + [done!] { addSubview(button) }

        setAccessibilityRole(.group)
        setAccessibilityLabel("About \(App.name)")
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Says what is true of this copy now, in the colour the dots are lit in now.
    func render() {
        display.lit = Look.accent
        display.set("ABOUT")
        caption.stringValue = About.version
        copyright.stringValue = About.copyright
        for (value, detail) in zip(values, About.details) { value.stringValue = detail.value }
        // A button takes its colour when it is drawn: this draws it again.
        done.isEnabled = true
        needsLayout = true
    }

    // MARK: Layout

    private var textWidth: CGFloat { Self.width - Self.margin * 2 }

    private func height(of field: NSTextField, width: CGFloat) -> CGFloat {
        let bounds = (field.stringValue as NSString).boundingRect(with: CGSize(width: width - 4, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: field.font ?? Look.font(12.5)])
        return ceil(bounds.height) + 2
    }

    private var trayHeight: CGFloat { CGFloat(values.count) * Self.rowHeight }

    /// How tall the card has to be for what it says.
    var fittingHeight: CGFloat {
        var height = Self.headerHeight + 4 + Self.iconSide + 14
        height += self.height(of: summary, width: textWidth) + 14
        height += trayHeight + 14
        height += self.height(of: privacy, width: textWidth) + 6
        height += 16 + 16
        return height + UpdateButton.height + 14
    }

    override func layout() {
        super.layout()
        let scale = dotScale
        let margin = Self.margin
        withoutAnimation {
            card.frame = bounds
            edge.frame = bounds
            edgeMask.frame = bounds
            edgeMask.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Look.cardRadius - 0.5, cornerHeight: Look.cardRadius - 0.5, transform: nil)
            display.contentsScale = scale
            let size = display.size
            display.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((Self.headerHeight - size.height) / 2).rounded(), width: size.width, height: size.height)
            display.redraw()
        }
        closeButton.frame = CGRect(x: 12, y: (Self.headerHeight - 20) / 2, width: 20, height: 20)

        var y = Self.headerHeight + 4
        icon.frame = CGRect(x: margin - 4, y: y, width: Self.iconSide, height: Self.iconSide)
        let textLeft = icon.frame.maxX + 12
        title.frame = CGRect(x: textLeft - 2, y: y + 9, width: bounds.width - textLeft - margin + 2, height: 26)
        caption.frame = CGRect(x: textLeft - 2, y: y + 37, width: bounds.width - textLeft - margin + 2, height: 17)
        y = icon.frame.maxY + 14

        let width = bounds.width - margin * 2
        summary.frame = CGRect(x: margin - 2, y: y, width: width + 4, height: height(of: summary, width: width))
        y = summary.frame.maxY + 14

        tray.frame = CGRect(x: margin, y: y, width: width, height: trayHeight)
        let inner: CGFloat = 14
        for index in values.indices {
            let rowY = CGFloat(index) * Self.rowHeight
            let nameWidth = ceil(names[index].intrinsicContentSize.width) + 2
            names[index].frame = CGRect(x: inner - 2, y: rowY + 6.5, width: nameWidth, height: 17)
            values[index].frame = CGRect(x: inner + nameWidth + 10, y: rowY + 6.5, width: width - inner * 2 - nameWidth - 8, height: 17)
            if index < lines.count {
                withoutAnimation { lines[index].frame = CGRect(x: inner, y: rowY + Self.rowHeight - 0.5, width: width - inner * 2, height: 1) }
            }
        }
        y = tray.frame.maxY + 14

        privacy.frame = CGRect(x: margin - 2, y: y, width: width + 4, height: height(of: privacy, width: width))
        y = privacy.frame.maxY + 6
        copyright.frame = CGRect(x: margin - 2, y: y, width: width + 4, height: 16)
        y = copyright.frame.maxY + 16

        var left = margin
        for button in links {
            let wide = button.fittingWidth
            button.frame = CGRect(x: left, y: y, width: wide, height: UpdateButton.height)
            left += wide + 8
        }
        let wide = max(done.fittingWidth, 64)
        done.frame = CGRect(x: bounds.width - margin - wide, y: y, width: wide, height: UpdateButton.height)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}
