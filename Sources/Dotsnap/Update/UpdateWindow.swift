import AppKit

/// Shows and puts away the update window. The window exists only while it is open.
@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    static let shared = UpdateWindowController()

    private(set) var window: UpdateWindow?
    private(set) var view: UpdateView?
    private var model: UpdateModel { Updates.model }

    /// `quietly` when the daily look found something by itself: the window comes to the front of what is on
    /// screen without taking the keyboard from whatever is being typed into.
    func show(quietly: Bool, offScreen: Bool = false) {
        if window == nil {
            let view = UpdateView(model: model)
            view.close = { [weak self] in self?.window?.performClose(nil) }
            let size = CGSize(width: UpdateView.width, height: view.fittingHeight)
            view.frame = CGRect(origin: .zero, size: size)
            let window = UpdateWindow(size: size)
            window.contentView = view
            window.initialFirstResponder = view
            window.delegate = self
            if offScreen {
                // Off every screen: a picture comes from the view, and nothing flashes up in front of anyone.
                window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            } else {
                window.center()
            }
            self.window = window
            self.view = view
        }
        model.changed = { [weak self] in self?.refresh() }
        refresh()
        if quietly {
            window?.orderFrontRegardless()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows what the model now says, and makes the window as tall as that needs with its top where it was.
    func refresh() {
        guard let window, let view else { return }
        view.render()
        let height = view.fittingHeight
        guard abs(height - window.frame.height) > 0.5 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: true, animate: window.isVisible && !Look.still && window.occlusionState.contains(.visible))
    }

    /// A download, or the moment the new copy takes this one's place, is not to be closed from under.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.busy {
            if case .restarting = model.phase { return false }
            model.cancel()
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        // Nothing in it is worth keeping between one version and the next.
        guard let closing = window else { return }
        model.changed = {}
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

/// The update window: a card with no title bar that can still take the keyboard, so Return installs and
/// Escape puts it away.
final class UpdateWindow: NSWindow {
    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        title = "\(App.name) Update"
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

    /// A window without a title bar has no close button for this to press, so it asks its delegate itself.
    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) ?? true { close() }
    }

    /// Return presses the lit button and Escape puts the window away, whatever inside it has the keyboard.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            switch event.keyCode {
            case 36, 76:
                if (contentView as? UpdateView)?.pressMain() == true { return }
            case 53:
                performClose(nil)
                return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

/// What the update window shows: what is new in the version that is out, and the one button that installs it.
final class UpdateView: NSView {
    static let width: CGFloat = 440
    static let headerHeight: CGFloat = 40
    /// The left and right edges everything in the card keeps to.
    static let margin: CGFloat = 16
    static let notesLimit: CGFloat = 268

    var close: () -> Void = {}

    private let model: UpdateModel
    private let card = CAGradientLayer()
    private let edge = CAGradientLayer()
    private let edgeMask = CAShapeLayer()
    private let display = DotDisplayLayer()
    private let closeButton = RoundButton(symbol: "xmark", help: "Close")
    private let emblem = UpdateEmblem()
    private let title = NSTextField(labelWithString: "")
    private let caption = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let tray = NSView()
    private let scroll = NSScrollView()
    private let overlay = UpdateNotesOverlay()
    private let notes: NSTextView
    private let progress = UpdateProgress()
    private var buttons: [UpdateButton] = []
    private var leading: [UpdateButton] = []
    private var main: UpdateButton?
    private var rowKey = ""
    private var notesKey = ""
    private var notesHeight: CGFloat = 0
    private var showsNotes = false
    private var observer: NSObjectProtocol?

    init(model: UpdateModel) {
        self.model = model
        // The notes are laid out by a layout manager of the app's own, for the rounded backs of code.
        let storage = NSTextStorage()
        let layout = UpdateNotesLayout()
        let container = NSTextContainer(size: CGSize(width: Self.width - Self.margin * 2 - 32, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        notes = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 200))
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
        // Room for nine letters and a little unlit either side of them.
        display.columns = 61
        layer?.addSublayer(display)
        for layer in [card, edge] { layer.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()] }

        closeButton.action = { [weak self] in self?.close() }
        addSubview(closeButton)
        addSubview(emblem)

        title.font = Look.font(17, .semibold)
        title.textColor = Look.text.ns()
        title.lineBreakMode = .byTruncatingTail
        caption.font = Look.font(12.5)
        caption.textColor = Look.secondary.ns()
        caption.lineBreakMode = .byTruncatingTail
        message.font = Look.font(12.5)
        message.isSelectable = false
        for field in [title, caption, message] { addSubview(field) }

        tray.wantsLayer = true
        tray.layer?.backgroundColor = Look.tray.cg()
        tray.layer?.cornerRadius = Look.trayRadius
        tray.layer?.cornerCurve = .continuous
        tray.layer?.masksToBounds = true
        notes.isEditable = false
        notes.isSelectable = true
        notes.drawsBackground = false
        notes.isRichText = true
        notes.textContainerInset = NSSize(width: 16, height: 14)
        notes.isVerticallyResizable = false
        notes.isHorizontallyResizable = false
        notes.isAutomaticLinkDetectionEnabled = false
        notes.setAccessibilityLabel("What is new")
        scroll.drawsBackground = false
        // The overlay draws how far down the notes one is; the system's bar would not sit well on the tray.
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .allowed
        scroll.documentView = notes
        scroll.contentView.postsBoundsChangedNotifications = true
        tray.addSubview(scroll)
        tray.addSubview(overlay)
        addSubview(tray)
        addSubview(progress)

        // Scrolling is the only thing that changes whether there is more below: nothing is polled.
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOverlay() }
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(App.name) update")
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Presses the button Return stands for. False when there is none to press.
    func pressMain() -> Bool {
        guard let main, main.isEnabled else { return false }
        main.press()
        return true
    }

    // MARK: What to say

    private var words: String {
        switch model.phase {
        case .idle, .checking: return "CHECKING"
        case .current: return "LATEST"
        case .available: return "UPDATE"
        case .downloading(let fraction): return "\(Int((fraction * 100).rounded()))%"
        case .verifying: return "VERIFYING"
        case .restarting: return "RESTART"
        case .byHand: return "READY"
        case .failed: return model.waiting ? "FAILED" : "NO ANSWER"
        }
    }

    private var titleWords: String {
        if let release = model.release, model.waiting { return "\(App.name) \(release.version) is available" }
        switch model.phase {
        case .current: return "\(App.name) is up to date"
        case .failed: return "The check did not go through"
        default: return "Checking for updates"
        }
    }

    private var captionWords: String {
        let mine = AppVersion.running.description
        if let release = model.release, model.waiting {
            return "You have \(mine)" + (release.size.map { " · \(Words.size(max(0, $0))) to download" } ?? "")
        }
        switch model.phase {
        case .current: return "Version \(mine) is the newest."
        case .failed(let why): return why
        default: return "Asking GitHub which version is the newest."
        }
    }

    /// The lines between the notes and the buttons: what went wrong, or what is left to do by hand.
    private var messageWords: (String, RGB)? {
        guard model.waiting else { return nil }
        switch model.phase {
        case .failed(let why): return (why, Look.red.mixed(with: .white, 0.12))
        case .byHand(let why): return ("\(App.name) cannot replace itself here: \(why). The new version is downloaded and checked. Open its disk image and drag \(App.name) onto Applications.", UpdateNotes.body)
        default: return nil
        }
    }

    func render() {
        let accent = Look.accent
        if case .failed = model.phase { display.lit = Look.red } else { display.lit = accent }
        display.set(words)
        title.stringValue = titleWords
        caption.stringValue = captionWords
        caption.toolTip = captionWords

        switch model.phase {
        case .idle, .checking: emblem.show(.arrow, busy: true)
        case .current: emblem.show(.tick, busy: false)
        case .available, .byHand: emblem.show(.arrow, busy: false)
        case .downloading, .verifying, .restarting: emblem.show(.arrow, busy: true)
        case .failed: emblem.show(.cross, busy: false)
        }

        switch model.phase {
        case .available, .downloading, .verifying, .restarting, .failed: showsNotes = model.waiting && !(model.release?.notes.isEmpty ?? true)
        default: showsNotes = false
        }
        tray.isHidden = !showsNotes
        if showsNotes, let text = model.release?.notes {
            let key = "\(accent)|\(text)"
            if key != notesKey {
                notesKey = key
                notes.textStorage?.setAttributedString(UpdateNotes.render(text, accent: accent))
                notes.linkTextAttributes = [.foregroundColor: accent.ns(), .cursor: NSCursor.pointingHand]
                if let layout = notes.layoutManager, let container = notes.textContainer {
                    layout.ensureLayout(for: container)
                    notesHeight = ceil(layout.usedRect(for: container).height) + notes.textContainerInset.height * 2
                }
            }
        }

        if let (text, color) = messageWords {
            message.stringValue = text
            message.textColor = color.ns()
            message.isHidden = false
        } else {
            message.isHidden = true
        }
        renderRow()
        needsLayout = true
    }

    /// The row at the foot: buttons, and while something is under way a line of dots that says how far it is.
    private func renderRow() {
        let key: String
        switch model.phase {
        case .idle, .checking: key = "checking"
        case .current: key = "current"
        case .available: key = "available"
        case .downloading: key = "downloading"
        case .verifying: key = "verifying"
        case .restarting: key = "restarting"
        case .byHand: key = "byHand"
        case .failed: key = model.waiting ? "failed" : "unanswered"
        }
        switch model.phase {
        case .idle, .checking: progress.show("One moment", fraction: nil)
        case .downloading(let fraction):
            // The display in the header has the percentage; here is how much that is.
            let size = model.release?.size.flatMap { $0 > 0 ? $0 : nil }
            progress.show("Downloading", fraction: fraction, figure: size.map { "\(Words.size(Int64(Double($0) * fraction))) of \(Words.size($0))" })
        case .verifying: progress.show("Checking it is signed by its developer and by Apple", fraction: nil)
        case .restarting: progress.show("Starting the new version", fraction: 1)
        default: progress.show(nil, fraction: 0)
        }
        guard key != rowKey || buttons.contains(where: { $0.accent != Look.accent }) else { return }
        rowKey = key
        buttons.forEach { $0.removeFromSuperview() }
        leading = []
        main = nil
        var trailing: [UpdateButton] = []
        let model = model
        let close = { [weak self] in self?.close() ?? () }
        switch key {
        case "available":
            leading = [UpdateButton("Skip This Version", help: "The daily look will not bring this version up again") { model.skip(); close() }]
            let install = UpdateButton("Install and Relaunch", kind: .primary) { model.install() }
            trailing = [UpdateButton("Later", action: close), install]
            main = install
        case "downloading", "verifying":
            trailing = [UpdateButton("Cancel") { model.cancel() }]
        case "byHand":
            let open = UpdateButton("Open Disk Image", kind: .primary) { model.openImage() }
            trailing = [UpdateButton("Close", action: close), open]
            main = open
        case "failed":
            leading = [UpdateButton("Download Page", help: "Open this version's page on GitHub") { model.openPage() }]
            let again = UpdateButton("Try Again", kind: .primary) { model.install() }
            trailing = [UpdateButton("Close", action: close), again]
            main = again
        case "unanswered":
            let again = UpdateButton("Try Again", kind: .primary) { model.check() }
            trailing = [UpdateButton("Close", action: close), again]
            main = again
        case "current":
            let ok = UpdateButton("OK", kind: .primary, action: close)
            trailing = [ok]
            main = ok
        case "checking":
            trailing = [UpdateButton("Close", action: close)]
        default: break
        }
        buttons = leading + trailing
        buttons.forEach(addSubview)
        self.trailing = trailing
    }

    private var trailing: [UpdateButton] = []

    // MARK: Layout

    private func messageHeight(width: CGFloat) -> CGFloat {
        let bounds = (message.stringValue as NSString).boundingRect(with: CGSize(width: width - 4, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: message.font ?? Look.font(12.5)])
        return ceil(bounds.height) + 2
    }

    private var trayHeight: CGFloat { min(notesHeight, Self.notesLimit) }

    /// How tall the card has to be for what it shows now.
    var fittingHeight: CGFloat {
        var height = Self.headerHeight + 4 + UpdateEmblem.side + 18
        if showsNotes { height += trayHeight + 14 }
        if !message.isHidden { height += messageHeight(width: Self.width - Self.margin * 2) + 14 }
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
        emblem.frame = CGRect(x: margin, y: y, width: UpdateEmblem.side, height: UpdateEmblem.side)
        let textLeft = emblem.frame.maxX + 14
        title.frame = CGRect(x: textLeft - 2, y: y + 7, width: bounds.width - textLeft - margin + 2, height: 22)
        caption.frame = CGRect(x: textLeft - 2, y: y + 31, width: bounds.width - textLeft - margin + 2, height: 17)
        y = emblem.frame.maxY + 18

        if showsNotes {
            tray.frame = CGRect(x: margin, y: y, width: bounds.width - margin * 2, height: trayHeight)
            scroll.frame = tray.bounds
            notes.frame = CGRect(x: 0, y: 0, width: tray.bounds.width, height: max(notesHeight, trayHeight))
            overlay.frame = tray.bounds
            updateOverlay()
            y = tray.frame.maxY + 14
        }
        if !message.isHidden {
            let height = messageHeight(width: bounds.width - margin * 2)
            message.frame = CGRect(x: margin - 2, y: y, width: bounds.width - margin * 2, height: height)
            y = message.frame.maxY + 14
        }

        // Buttons from the right; what is left over on the left is for the skip button or the line of dots.
        var right = bounds.width - margin
        for button in trailing.reversed() {
            let width = button.fittingWidth
            button.frame = CGRect(x: right - width, y: y, width: width, height: UpdateButton.height)
            right -= width + 8
        }
        var left = margin
        for button in leading {
            let width = button.fittingWidth
            button.frame = CGRect(x: left, y: y, width: width, height: UpdateButton.height)
            left += width + 8
        }
        progress.frame = CGRect(x: margin, y: y, width: max(right - margin - (trailing.isEmpty ? 0 : 6), 0), height: UpdateButton.height)
    }

    /// The notes fade out at whichever end there is more to scroll to, and a mark says how far along they are.
    private func updateOverlay() {
        let visible = scroll.contentView.bounds
        overlay.show(offset: visible.minY, visible: visible.height, total: notes.frame.height)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// Debug: the notes scrolled `down` points, for a picture of the rest of a long release.
    func debugScroll(_ down: CGFloat) {
        let most = max(notes.frame.height - scroll.contentView.bounds.height, 0)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(down, most)))
        scroll.reflectScrolledClipView(scroll.contentView)
        updateOverlay()
    }
}

/// The picture beside the title: an arrow into a tray, a tick, or a cross, in dots.
final class UpdateEmblem: NSView {
    enum Picture { case arrow, tick, cross }

    static let side: CGFloat = 56
    private static let pitch: CGFloat = 4

    private let dim = CALayer()
    private let glyph = CALayer()
    private var picture = Picture.arrow
    private var busy = false
    private var drawnKey = ""

    private static let tick = [
        "........##",
        ".......###",
        "......###.",
        "##...###..",
        "###.###...",
        ".#####....",
        "..###.....",
        "...#......",
    ]

    private static let cross = [
        "##......##",
        "###....###",
        ".###..###.",
        "..######..",
        "...####...",
        "...####...",
        "..######..",
        ".###..###.",
        "###....###",
        "##......##",
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.tray.cg()
        layer?.cornerRadius = Look.trayRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(dim)
        layer?.addSublayer(glyph)
        for layer in [dim, glyph] { layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()] }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    func show(_ picture: Picture, busy: Bool) {
        self.picture = picture
        self.busy = busy
        redraw()
    }

    override func layout() {
        super.layout()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    private func redraw() {
        let scale = dotScale
        let ink = picture == .cross ? Look.red : Look.accent
        let key = "\(picture)|\(scale)|\(ink)|\(bounds.size)"
        if key != drawnKey, bounds.width > 0 {
            drawnKey = key
            let rows: [String]
            switch picture {
            case .arrow: rows = Dots.dropGlyph
            case .tick: rows = Self.tick
            case .cross: rows = Self.cross
            }
            withoutAnimation {
                for layer in [dim, glyph] {
                    layer.frame = bounds
                    layer.contentsScale = scale
                }
                dim.contents = Dots.field(size: bounds.size, pitch: Self.pitch, scale: scale, color: RGB.white.cg(0.06))
                glyph.contents = Dots.glyph(rows, size: bounds.size, pitch: Self.pitch, scale: scale, color: ink.cg())
            }
        }
        // While something is under way the picture breathes: one animation the render server runs by itself.
        let breathing = glyph.animation(forKey: "breathe") != nil
        if busy, !breathing, !Look.still {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.35
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glyph.add(breathe, forKey: "breathe")
        } else if !busy, breathing {
            glyph.removeAnimation(forKey: "breathe")
        }
    }
}

/// A line of words over a line of dots that fills as a download arrives, or has a lit stretch travelling along
/// it while there is no knowing how long something will take.
final class UpdateProgress: NSView {
    private static let pitch: CGFloat = 4
    private static let rows = 2

    private let label = NSTextField(labelWithString: "")
    private let figure = NSTextField(labelWithString: "")
    private let dim = CALayer()
    private let lit = CALayer()
    private let cover = CALayer()
    private var fraction: Double? = 0
    private var drawnKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        label.font = Look.font(12)
        label.textColor = Look.label.ns()
        label.lineBreakMode = .byTruncatingTail
        figure.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        figure.textColor = Look.secondary.ns()
        figure.alignment = .right
        addSubview(label)
        addSubview(figure)
        layer?.addSublayer(dim)
        cover.backgroundColor = NSColor.black.cgColor
        cover.anchorPoint = .zero
        lit.mask = cover
        layer?.addSublayer(lit)
        for layer in [dim, lit] { layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()] }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    /// `words` nil hides the line. `fraction` nil is work of unknown length. `figure` is set at the right.
    func show(_ words: String?, fraction: Double?, figure text: String? = nil) {
        isHidden = words == nil
        guard let words else {
            cover.removeAnimation(forKey: "travel")
            return
        }
        label.stringValue = words
        label.toolTip = words
        figure.stringValue = text ?? ""
        self.fraction = fraction
        setAccessibilityLabel(words + (figure.stringValue.isEmpty ? "" : " \(figure.stringValue)"))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let scale = dotScale
        let columns = Int(bounds.width / Self.pitch)
        let bar = CGRect(x: 0, y: bounds.height - CGFloat(Self.rows) * Self.pitch - 2, width: CGFloat(columns) * Self.pitch, height: CGFloat(Self.rows) * Self.pitch)
        let room = figure.stringValue.isEmpty ? 0 : ceil(figure.intrinsicContentSize.width) + 2
        figure.frame = CGRect(x: bar.maxX - room + 2, y: 0, width: room, height: 16)
        label.frame = CGRect(x: -2, y: 0, width: max(bar.width - room + 2 - (room > 0 ? 8 : 0), 0), height: 16)
        guard columns > 0 else { return }
        let accent = Look.accent
        let key = "\(columns)|\(scale)|\(accent)"
        withoutAnimation {
            dim.frame = bar
            lit.frame = bar
            if key != drawnKey {
                drawnKey = key
                dim.contentsScale = scale
                lit.contentsScale = scale
                dim.contents = Dots.field(size: bar.size, pitch: Self.pitch, scale: scale, color: RGB.white.cg(0.1))
                lit.contents = Dots.field(size: bar.size, pitch: Self.pitch, scale: scale, color: accent.cg())
            }
        }
        if let fraction {
            cover.removeAnimation(forKey: "travel")
            // Whole dots only, and the render server slides the edge along to them.
            let width = (CGFloat(columns) * CGFloat(min(max(fraction, 0), 1))).rounded() * Self.pitch
            CATransaction.begin()
            CATransaction.setAnimationDuration(Look.still ? 0 : 0.25)
            cover.frame = CGRect(x: 0, y: 0, width: width, height: bar.height)
            CATransaction.commit()
        } else {
            let stretch = CGFloat(min(8, columns)) * Self.pitch
            withoutAnimation { cover.frame = CGRect(x: ((bar.width - stretch) / 3 / Self.pitch).rounded() * Self.pitch, y: 0, width: stretch, height: bar.height) }
            if cover.animation(forKey: "travel") == nil, !Look.still {
                let travel = CABasicAnimation(keyPath: "position.x")
                travel.fromValue = -stretch
                travel.toValue = bar.width
                travel.duration = 1.3
                travel.repeatCount = .infinity
                travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                cover.add(travel, forKey: "travel")
            }
        }
    }
}

/// What lies over the notes: a fade at whichever end there is more to scroll to, and a slim mark that says how
/// far down one is. It is drawn here because the system's scroll bar brings a track of its own colour with it
/// on Macs set to show scroll bars always. Clicks go through it.
final class UpdateNotesOverlay: NSView {
    private let top = CAGradientLayer()
    private let bottom = CAGradientLayer()
    private let mark = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        // The layer counts downwards as the view does, so a gradient's first colour is its upper one.
        top.colors = [Look.tray.cg(0.96), Look.tray.cg(0)]
        bottom.colors = [Look.tray.cg(0), Look.tray.cg(0.96)]
        mark.backgroundColor = RGB.white.cg(0.2)
        mark.cornerRadius = 1.75
        for layer in [top, bottom, mark] {
            layer.opacity = 0
            layer.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
            self.layer?.addSublayer(layer)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `offset` is how far the notes are scrolled, `visible` how much of them shows, `total` how tall they are.
    func show(offset: CGFloat, visible: CGFloat, total: CGFloat) {
        let overflow = total - visible
        let scrolls = overflow > 1 && visible > 0
        withoutAnimation {
            top.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 26)
            bottom.frame = CGRect(x: 0, y: bounds.height - 34, width: bounds.width, height: 34)
            if scrolls {
                let track = bounds.height - 16
                let length = max((track * visible / total).rounded(), 24)
                let along = min(max(offset / overflow, 0), 1)
                mark.frame = CGRect(x: bounds.width - 7.5, y: 8 + ((track - length) * along).rounded(), width: 3.5, height: length)
            }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Look.still ? 0 : 0.18)
        top.opacity = scrolls && offset > 6 ? 1 : 0
        bottom.opacity = scrolls && overflow - offset > 6 ? 1 : 0
        mark.opacity = scrolls ? 1 : 0
        CATransaction.commit()
    }
}

/// A button of the update window: a word or two on a rounded back, lit in the accent when it is the one to press.
final class UpdateButton: NSView {
    enum Kind { case plain, primary }

    static let height: CGFloat = 30

    let kind: Kind
    private(set) var accent = Look.accent
    var isEnabled = true { didSet { redraw() } }
    private let action: () -> Void
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { redraw() } }
    private var pressed = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    init(_ title: String, kind: Kind = .plain, help: String? = nil, action: @escaping () -> Void) {
        self.kind = kind
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        label.stringValue = title
        label.font = Look.font(13, kind == .primary ? .semibold : .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        toolTip = help
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // The words belong to the button: a click on them is a click on it.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    var fittingWidth: CGFloat {
        ceil(label.intrinsicContentSize.width) + (kind == .primary ? 30 : 26)
    }

    override func layout() {
        super.layout()
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = CGRect(x: 4, y: ((bounds.height - height) / 2).rounded(.down), width: bounds.width - 8, height: height)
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
        if inside, was { press() }
    }

    func press() {
        guard isEnabled else { return }
        action()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return isEnabled
    }

    private func redraw() {
        accent = Look.accent
        let back: RGB
        let ink: RGB
        switch kind {
        case .primary:
            back = pressed ? accent.mixed(with: .black, 0.14) : hovering ? accent.mixed(with: .white, 0.16) : accent
            ink = RGB(0x141517)
        case .plain:
            back = pressed ? Look.buttonHover.mixed(with: .white, 0.08) : hovering ? Look.buttonHover : Look.button
            ink = hovering ? Look.text : Look.label
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        layer?.backgroundColor = back.cg()
        layer?.opacity = isEnabled ? 1 : 0.45
        CATransaction.commit()
        label.textColor = ink.ns()
    }
}
