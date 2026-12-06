import AppKit

/// Where one of macOS's permissions stands, with the button that asks for it or leads to System Settings.
/// The welcome page and Settings both show it.
@MainActor
final class PermissionControl: FlippedView {
    enum Kind {
        /// Taking pictures of the screen: needed for every capture.
        case screen
        /// Putting files into the folder captures are saved in, where macOS guards that folder.
        case folder
    }

    let kind: Kind
    let status = Make.label(size: 12.5, weight: .medium, color: Look.accent)
    let button = QuietButton("Allow")
    /// Called when the answer may have changed, so whoever shows the control can say so too.
    var onChange: () -> Void = {}
    private var watch: Timer?

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: QuietButton.height))
        addSubview(status)
        addSubview(button)
        button.action = { [weak self] in self?.press() }
        // Coming back from System Settings is when the answer has most likely changed.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true, !self.isHiddenOrHasHiddenAncestor else { return }
                self.refresh()
                self.onChange()
            }
        }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Whether macOS has said yes, or there is nothing to say yes to.
    var allowed: Bool {
        switch kind {
        case .screen: return Permission.state == .granted
        case .folder: return FolderAccess.state == .granted || FolderAccess.state == .free
        }
    }

    /// What the control says, as one line.
    var words: String {
        if button.isHidden { return status.stringValue }
        return status.stringValue.isEmpty ? button.title : "\(status.stringValue), \(button.title)"
    }

    func press() {
        switch kind {
        case .screen:
            // macOS shows its question once. After that the switch is in System Settings.
            if Permission.wasAsked { Permission.openSystemSettings() } else { Permission.ask() }
            refresh()
            onChange()
        case .folder:
            switch FolderAccess.state {
            case .unasked:
                FolderAccess.ask { [weak self] in
                    self?.refresh()
                    self?.onChange()
                }
            case .denied:
                FolderAccess.openSystemSettings()
            case .granted, .free:
                break
            }
        }
    }

    func refresh() {
        var word = "", colour = Look.accent, press: String?
        switch kind {
        case .screen:
            if Permission.state == .granted {
                word = "Allowed"
            } else {
                press = Permission.wasAsked ? "Open System Settings" : "Allow"
            }
        case .folder:
            switch FolderAccess.state {
            case .free: (word, colour) = ("Not needed", Look.secondary)
            case .unasked: press = "Allow"
            case .granted: word = "Allowed"
            case .denied: (word, colour, press) = ("Not allowed", Look.red, "Open System Settings")
            }
        }
        status.stringValue = word
        status.textColor = colour.ns()
        status.isHidden = word.isEmpty
        button.isHidden = press == nil
        if let press { button.title = press }
        setFrameSize(CGSize(width: fitting, height: QuietButton.height))
        setAccessibilityLabel(words)
        needsLayout = true
        superview?.needsLayout = true
        watchScreen()
    }

    /// The width the word and the button need.
    var fitting: CGFloat {
        let word = status.isHidden ? 0 : ceil(status.attributedStringValue.size().width) + 6
        let press = button.isHidden ? 0 : button.fitting
        return word + (word > 0 && press > 0 ? 10 : 0) + press
    }

    override func layout() {
        super.layout()
        let press = button.isHidden ? 0 : button.fitting
        button.frame = CGRect(x: bounds.width - press, y: 0, width: press, height: QuietButton.height)
        let right = button.isHidden ? bounds.width : button.frame.minX - 10
        let word = ceil(status.attributedStringValue.size().width) + 6
        status.frame = CGRect(x: right - word, y: (bounds.height - 17) / 2, width: word, height: 17)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// While it can be seen, looks once a second whether the switch for the screen was flipped: macOS does
    /// not say when it is. Asking what the answer is never brings up a question.
    private func watchScreen() {
        guard kind == .screen, watch == nil, window != nil, App.scratchHome == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard self.window?.isVisible == true, !self.isHiddenOrHasHiddenAncestor else { return }
                guard (Permission.state == .granted) != self.button.isHidden else { return }
                self.refresh()
                self.onChange()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }
}

/// One permission on the welcome page: what it is, whether Dotsnap needs it, what for, and where it stands.
@MainActor
final class PermissionRow: FlippedView {
    let name = Make.label(size: 13.5, weight: .semibold, color: Look.text)
    let need = Make.label(size: 9.5, weight: .semibold, color: Look.tertiary)
    let why = Make.label(size: 12.5, color: Look.secondary)
    let control: PermissionControl
    private let lamp = CALayer.plain()
    private let rule = CALayer.plain()
    var ruled = true { didSet { rule.isHidden = !ruled } }

    static let height: CGFloat = 82

    init(_ kind: PermissionControl.Kind) {
        control = PermissionControl(kind)
        super.init(frame: .zero)
        wantsLayer = true
        why.maximumNumberOfLines = 2
        why.lineBreakMode = .byWordWrapping
        why.cell?.wraps = true
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(lamp)
        layer?.addSublayer(rule)
        for view in [name, need, why, control] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Sets the words, and lights the dot when macOS has said yes.
    func set(name: String, needed: Bool, why: String) {
        self.name.stringValue = name
        need.stringValue = needed ? "NEEDED" : "OPTIONAL"
        need.textColor = (needed ? Look.accent : Look.tertiary).ns()
        self.why.stringValue = why
        control.refresh()
        setAccessibilityLabel("\(name), \(needed ? "needed" : "optional"). \(why) \(control.words)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let left: CGFloat = 44
        let size = control.frame.size
        control.frame = CGRect(x: bounds.width - 18 - size.width, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        let wide = ceil(name.attributedStringValue.size().width) + 4
        name.frame = CGRect(x: left, y: 14, width: wide, height: 18)
        need.frame = CGRect(x: left + wide + 6, y: 18, width: 80, height: 13)
        why.frame = CGRect(x: left, y: 36, width: max(control.frame.minX - left - 20, 80), height: 34)
        withoutAnimation {
            let lit = control.allowed
            lamp.frame = CGRect(x: 20, y: 18, width: 10, height: 10)
            lamp.cornerRadius = 5
            lamp.backgroundColor = lit ? Look.accent.cg() : RGB.white.cg(0.12)
            lamp.shadowColor = Look.accent.cg()
            lamp.shadowOpacity = lit ? 0.7 : 0
            lamp.shadowRadius = 4
            lamp.shadowOffset = .zero
            rule.frame = CGRect(x: 18, y: bounds.height - 1, width: bounds.width - 36, height: 1)
        }
    }
}

/// What the window shows the first time the app is opened: what macOS will ask about, and what each is for.
/// Nothing here asks macOS by itself: each question comes up only when its button is pressed.
@MainActor
final class WelcomePane: FlippedView {
    private let glyph = GlyphView(Dots.viewfinder, pitch: 5)
    private let title = Make.label("Welcome to Dotsnap", size: 22, weight: .semibold, color: Look.text)
    private let line = Make.label("macOS asks you before an app may do these two things. Here is what each is for.", size: 13, color: Look.secondary)
    private let card = CardView()
    let screen = PermissionRow(.screen)
    let folder = PermissionRow(.folder)
    private let after = Make.label("After you allow screen recording, macOS may ask to quit and reopen Dotsnap.", size: 12, color: Look.tertiary)
    let start = PillButton("Get Started")
    private let later = Make.label("Both are in Settings too.", size: 12, color: Look.tertiary)
    var onDone: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        for label in [title, line, after, later] { label.alignment = .center }
        card.addSubview(screen)
        card.addSubview(folder)
        folder.ruled = false
        for view in [glyph, title, line, card, after, start, later] as [NSView] { addSubview(view) }
        start.action = { [weak self] in self?.onDone() }
        screen.control.onChange = { [weak self] in self?.refresh() }
        folder.control.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        screen.set(name: "Screen recording", needed: true, why: "To take a capture. Dotsnap looks at the screen only when you press a shortcut or choose a capture.")
        if let name = FolderAccess.name {
            folder.set(name: "\(name) folder", needed: false, why: "To save captures there. Skip it if you only copy them, or save into another folder.")
        } else {
            folder.set(name: "Save folder", needed: false, why: "Captures are saved in \(Exporter.folderWords(Preferences.shared.saveFolder)), which needs no permission.")
        }
        after.isHidden = screen.control.allowed
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let middle = bounds.width / 2
        let width = min(bounds.width - 80, 580)
        let tall = glyph.frame.height + 22 + 28 + 8 + 18 + 26 + PermissionRow.height * 2 + 16 + 16 + 24 + PillButton.height + 12 + 16
        var y = max(((bounds.height - tall) / 2).rounded(), 26)
        glyph.frame = CGRect(x: (middle - glyph.frame.width / 2).rounded(), y: y, width: glyph.frame.width, height: glyph.frame.height)
        y += glyph.frame.height + 22
        title.frame = CGRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 8
        line.frame = CGRect(x: 0, y: y, width: bounds.width, height: 18)
        y += 18 + 26
        card.frame = CGRect(x: (middle - width / 2).rounded(), y: y, width: width, height: PermissionRow.height * 2)
        screen.frame = CGRect(x: 0, y: 0, width: width, height: PermissionRow.height)
        folder.frame = CGRect(x: 0, y: PermissionRow.height, width: width, height: PermissionRow.height)
        y += card.frame.height + 16
        after.frame = CGRect(x: 0, y: y, width: bounds.width, height: 16)
        y += 16 + 24
        start.frame = CGRect(x: (middle - start.fitting / 2).rounded(), y: y, width: start.fitting, height: PillButton.height)
        y += PillButton.height + 12
        later.frame = CGRect(x: 0, y: y, width: bounds.width, height: 16)
    }
}
