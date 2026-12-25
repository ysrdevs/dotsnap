import AppKit

/// A picture made of dots, as a view.
final class GlyphView: NSView {
    private let rows: [String]
    private let pitch: CGFloat

    init(_ rows: [String], pitch: CGFloat = 7) {
        self.rows = rows
        self.pitch = pitch
        super.init(frame: CGRect(origin: .zero, size: Dots.glyphSize(rows, pitch: pitch)))
        wantsLayer = true
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        withoutAnimation {
            layer?.contentsScale = dotScale
            layer?.contentsGravity = .center
            layer?.contents = Dots.glyph(rows, pitch: pitch, scale: dotScale, color: Look.accent.cg(), unlit: RGB.white.cg(0.07))
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

/// What the window shows before anything has been captured: the three ways to capture, with their shortcuts.
@MainActor
final class EmptyPane: FlippedView {
    private let glyph = GlyphView(Dots.viewfinder)
    private let title = Make.label("Nothing captured yet", size: 20, weight: .semibold, color: Look.text)
    private let line = Make.label("Press a shortcut in any app, or start here.", size: 13, color: Look.secondary)
    private var keys: [CaptureMode: DotDisplayView] = [:]
    private var names: [CaptureMode: NSTextField] = [:]
    let start = PillButton("Capture Area")

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.alignment = .center
        line.alignment = .center
        for view in [glyph, title, line, start] as [NSView] { addSubview(view) }
        for mode in CaptureMode.allCases {
            let key = DotDisplayView(columns: 90, pitch: 2, align: .right)
            key.display.unlit = nil
            keys[mode] = key
            let name = Make.label(mode.title, size: 13, color: Look.label)
            names[mode] = name
            addSubview(key)
            addSubview(name)
        }
        // No menu to wait for, and the window this is in is never in a picture.
        start.action = { Capturer.start(.area) }
        NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A shortcut as a dot display writes it: the modifier keys as words the dot letters have.
    static func dotWords(_ shortcut: Shortcut?) -> String {
        guard let shortcut else { return "NO KEYS" }
        var parts: [String] = []
        if shortcut.modifiers.contains(.control) { parts.append("CTRL") }
        if shortcut.modifiers.contains(.option) { parts.append("OPT") }
        if shortcut.modifiers.contains(.shift) { parts.append("SHIFT") }
        if shortcut.modifiers.contains(.command) { parts.append("CMD") }
        let key = Shortcut.keyName(shortcut.keyCode)
        parts.append(DotFont.rows(key.first ?? " ") == DotFont.rows(" ") && key != "Space" ? "KEY" : key.uppercased())
        return parts.joined(separator: " ")
    }

    func refresh() {
        for mode in CaptureMode.allCases {
            keys[mode]?.set(Self.dotWords(Hotkeys.shortcut(for: mode)), lit: Hotkeys.shortcut(for: mode) == nil ? Look.tertiary : Look.accent)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let middle = bounds.width / 2
        var y = max((bounds.height - 360) / 2, 60)
        glyph.frame = CGRect(x: (middle - glyph.frame.width / 2).rounded(), y: y, width: glyph.frame.width, height: glyph.frame.height)
        y += glyph.frame.height + 28
        title.frame = CGRect(x: 0, y: y, width: bounds.width, height: 26)
        y += 30
        line.frame = CGRect(x: 0, y: y, width: bounds.width, height: 18)
        y += 44
        for mode in [CaptureMode.area, .window, .screen] {
            guard let key = keys[mode], let name = names[mode] else { continue }
            let size = key.display.size
            key.frame = CGRect(x: middle - 14 - size.width, y: y + 2, width: size.width, height: size.height)
            name.frame = CGRect(x: middle + 14, y: y, width: 240, height: 18)
            y += 30
        }
        y += 22
        start.frame = CGRect(x: (middle - start.fitting / 2).rounded(), y: y, width: start.fitting, height: PillButton.height)
    }
}

/// What the window shows while macOS has not allowed captures: why, and the button that asks.
@MainActor
final class PermissionPane: FlippedView {
    private let glyph = GlyphView(Dots.viewfinder)
    private let title = Make.label("Dotsnap may not see the screen yet", size: 20, weight: .semibold, color: Look.text)
    private let text = Make.label(size: 13, color: Look.secondary)
    private let after = Make.label("After you switch it on, macOS may ask to quit and reopen Dotsnap.", size: 12, color: Look.tertiary)
    let ask = PillButton("Ask macOS")
    let open = QuietButton("Open System Settings")
    var onDone: () -> Void = {}
    /// macOS shows its question once, ever: after that only System Settings can change the answer.
    private var asked: Bool { Permission.wasAsked }
    private var watch: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.alignment = .center
        after.alignment = .center
        text.alignment = .center
        text.maximumNumberOfLines = 3
        text.lineBreakMode = .byWordWrapping
        text.stringValue = "macOS asks before an app may take pictures of the screen. Dotsnap looks only when you press a shortcut or choose a capture, and every picture stays on this Mac."
        for view in [glyph, title, text, after, ask, open] as [NSView] { addSubview(view) }
        ask.action = { [weak self] in
            guard let self else { return }
            // macOS shows its question once. After that the switch is in System Settings.
            if self.asked { Permission.openSystemSettings() } else { Permission.ask() }
            self.refresh()
        }
        open.action = { Permission.openSystemSettings() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        ask.title = asked ? "Open System Settings" : "Ask macOS"
        open.isHidden = asked
        // Once macOS says yes there is nothing more to say here.
        if Permission.state == .granted, !isHidden, App.scratchHome == nil { onDone() }
        if watch == nil, App.scratchHome == nil, !isHidden {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isHidden || self.window?.isVisible != true {
                        self.watch?.invalidate()
                        self.watch = nil
                    } else if Permission.state == .granted {
                        self.onDone()
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            watch = timer
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let middle = bounds.width / 2
        var y = max((bounds.height - 360) / 2, 60)
        glyph.frame = CGRect(x: (middle - glyph.frame.width / 2).rounded(), y: y, width: glyph.frame.width, height: glyph.frame.height)
        y += glyph.frame.height + 28
        title.frame = CGRect(x: 0, y: y, width: bounds.width, height: 26)
        y += 36
        let width = min(bounds.width - 80, 460)
        text.frame = CGRect(x: (middle - width / 2).rounded(), y: y, width: width, height: 54)
        y += 72
        let both = ask.fitting + (open.isHidden ? 0 : 10 + open.fitting)
        ask.frame = CGRect(x: (middle - both / 2).rounded(), y: y, width: ask.fitting, height: PillButton.height)
        open.frame = CGRect(x: ask.frame.maxX + 10, y: y, width: open.fitting, height: QuietButton.height)
        y += 46
        after.frame = CGRect(x: 0, y: y, width: bounds.width, height: 16)
    }
}

/// A field that shows a shortcut and takes a new one: click it, then press the keys.
@MainActor
final class ShortcutField: NSView {
    let mode: CaptureMode
    private let label = CATextLayer()
    private let clear = RoundButton(symbol: "xmark", help: "No shortcut")
    private(set) var recording = false { didSet { redraw() } }

    static let size = CGSize(width: 168, height: 28)

    init(_ mode: CaptureMode) {
        self.mode = mode
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        label.fontSize = 13
        label.font = Look.font(13, .medium)
        label.alignmentMode = .center
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(label)
        clear.pointSize = 7.5
        clear.action = { [weak self] in self?.take(nil) }
        addSubview(clear)
        setAccessibilityRole(.button)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var shortcut: Shortcut? { Preferences.shared.shortcuts[mode] ?? nil }

    override func layout() {
        super.layout()
        withoutAnimation {
            label.contentsScale = dotScale
            label.frame = CGRect(x: 8, y: (bounds.height - 17) / 2 - 0.5, width: bounds.width - 16, height: 17)
        }
        clear.frame = CGRect(x: bounds.width - 6 - 16, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }

    override func mouseDown(with event: NSEvent) {
        begin()
    }

    /// Starts waiting for keys. The app's own shortcuts are let go meanwhile, so one of them can be typed.
    func begin() {
        guard !recording else { return }
        recording = true
        Hotkeys.paused = true
        if App.scratchHome == nil { Hotkeys.release() }
        window?.makeFirstResponder(self)
    }

    func end() {
        guard recording else { return }
        recording = false
        Hotkeys.paused = false
        Hotkeys.apply()
    }

    /// Keeps a shortcut, or none, and stops waiting.
    func take(_ shortcut: Shortcut?) {
        recording = false
        Hotkeys.paused = false
        Hotkeys.set(shortcut, for: mode)
        redraw()
    }

    override func resignFirstResponder() -> Bool {
        end()
        return super.resignFirstResponder()
    }

    /// What a key does while waiting. Returns whether the key was used.
    func press(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard recording else { return false }
        if keyCode == 53 { end(); return true }
        let pressed = Shortcut(keyCode: UInt32(keyCode), modifiers: modifiers)
        if (keyCode == 51 || keyCode == 117) && pressed.modifiers.isEmpty { take(nil); return true }
        // A key by itself is something people type: it needs Command, Control or Option with it.
        guard pressed.isUsable else {
            if App.scratchHome == nil { NSSound.beep() }
            return true
        }
        take(pressed)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !press(keyCode: event.keyCode, modifiers: event.modifierFlags) { super.keyDown(with: event) }
    }

    /// Keys with Command go to the menus first: while waiting, they are taken here instead.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        return press(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    var words: String {
        if recording { return "Press the keys" }
        return shortcut?.words ?? "None"
    }

    func redraw() {
        setAccessibilityLabel("\(mode.short) shortcut: \(words)")
        let taken = Hotkeys.standing[mode] == .taken
        withoutAnimation {
            label.string = words
            label.foregroundColor = (recording ? Look.accent : (shortcut == nil ? Look.tertiary : (taken ? Look.red : Look.label))).cg()
            layer?.backgroundColor = Look.well.cg()
            layer?.borderColor = recording ? Look.accent.cg() : RGB.white.cg(0.1)
        }
        clear.isHidden = recording || shortcut == nil
    }
}

/// One line of a settings card: what it is on the left, the control on the right.
final class SettingRow: FlippedView {
    let name: NSTextField
    let detail = Make.label(size: 11.5, color: Look.secondary)
    let control: NSView?
    private let rule = CALayer.plain()
    var ruled = true { didSet { rule.isHidden = !ruled } }

    static let height: CGFloat = 46

    init(_ title: String, detail: String = "", control: NSView? = nil) {
        name = Make.label(title, size: 13, color: Look.label)
        self.control = control
        super.init(frame: .zero)
        wantsLayer = true
        self.detail.stringValue = detail
        addSubview(name)
        addSubview(self.detail)
        if let control { addSubview(control) }
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(rule)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        var right = bounds.width - 16
        if let control {
            let size = (control as? MenuButton).map { CGSize(width: $0.fitting, height: MenuButton.height) }
                ?? (control as? QuietButton).map { CGSize(width: $0.fitting, height: QuietButton.height) }
                ?? control.frame.size
            control.frame = CGRect(x: right - size.width, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            right = control.frame.minX - 12
        }
        let hasDetail = !detail.stringValue.isEmpty
        detail.isHidden = !hasDetail
        name.frame = CGRect(x: 16, y: hasDetail ? 7 : 14, width: max(right - 16, 40), height: 17)
        detail.frame = CGRect(x: 16, y: 25, width: max(right - 16, 40), height: 15)
        withoutAnimation { rule.frame = CGRect(x: 16, y: bounds.height - 1, width: bounds.width - 32, height: 1) }
    }
}

/// Everything that can be chosen, in cards.
@MainActor
final class SettingsPane: FlippedView {
    private let title = Make.label("Settings", size: 20, weight: .semibold, color: Look.text)
    private let version = Make.label(size: 12.5, color: Look.secondary)
    let done = QuietButton("Done")
    private let scroll = NSScrollView()
    private let page = FlippedView()
    private var groups: [(heading: NSTextField, card: CardView, rows: [SettingRow])] = []
    var onDone: () -> Void = {}

    private(set) var fields: [CaptureMode: ShortcutField] = [:]
    private var shortcutRows: [CaptureMode: SettingRow] = [:]
    let copies = DotSwitch(help: "Copy to the clipboard")
    let saves = DotSwitch(help: "Save to the folder")
    let card = DotSwitch(help: "Show in the corner")
    let shadows = DotSwitch(help: "Shadow around a window")
    let login = DotSwitch(help: "Open at login")
    let menuBar = DotSwitch(help: "Show in the menu bar")
    let updates = DotSwitch(help: "Look for updates daily")
    let format = MenuButton("PNG")
    let folder = MenuButton("Desktop")
    let keep = MenuButton("50")
    let clearAll = QuietButton("Clear History")
    let check = QuietButton("Check Now")
    private(set) var historyRow: SettingRow?
    /// The room last measured, and the captures it was measured for.
    private(set) var room: (kept: [String], bytes: Int64)?
    private var loginRow: SettingRow?
    private var colourRow: SettingRow?
    private var colours: [Accent: Swatchlike] = [:]
    let screenAccess = PermissionControl(.screen)
    let folderAccess = PermissionControl(.folder)
    private var folderRow: SettingRow?

    /// A round patch of one of the colours the app is lit in.
    final class Swatchlike: NSView {
        var action: (() -> Void)?
        let accent: Accent
        var isOn = false { didSet { needsLayout = true } }
        private let disc = CALayer.plain()

        init(_ accent: Accent) {
            self.accent = accent
            super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
            wantsLayer = true
            layer?.addSublayer(disc)
            toolTip = accent.title
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(accent.title)
        }

        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { action?() }
        override func accessibilityPerformPress() -> Bool { action?(); return true }

        override func layout() {
            super.layout()
            withoutAnimation {
                layer?.cornerRadius = bounds.height / 2
                layer?.borderWidth = 2
                layer?.borderColor = isOn ? Look.text.cg() : RGB.white.cg(0)
                disc.frame = bounds.insetBy(dx: 4, dy: 4)
                disc.cornerRadius = disc.bounds.height / 2
                disc.backgroundColor = accent.rgb.cg()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = page
        scroll.automaticallyAdjustsContentInsets = false
        for view in [title, version, done, scroll] as [NSView] { addSubview(view) }
        done.action = { [weak self] in self?.onDone() }
        version.stringValue = "\(App.name) \(App.version)"

        var rows: [SettingRow] = []
        for mode in [CaptureMode.area, .window, .screen] {
            let field = ShortcutField(mode)
            fields[mode] = field
            let row = SettingRow(mode.short, control: field)
            shortcutRows[mode] = row
            rows.append(row)
        }
        add("Shortcuts", rows)

        copies.onChange = { Preferences.shared.copiesAfterCapture = $0 }
        saves.onChange = { Preferences.shared.savesAfterCapture = $0 }
        card.onChange = { Preferences.shared.showsCard = $0 }
        add("After a capture", [
            SettingRow("Copy it", detail: "Ready to paste the moment it is taken", control: copies),
            SettingRow("Save it", detail: "Into the folder chosen below", control: saves),
            SettingRow("Show it in the corner", detail: "A small picture to drag, pin or open", control: card),
        ])

        format.action = { [weak self] button in
            Make.popUp(FileFormat.allCases.map { format in
                ActionItem(format.title, checked: Preferences.shared.format == format) {
                    Preferences.shared.format = format
                    self?.refresh()
                }
            }, under: button)
        }
        folder.action = { [weak self] button in
            Make.popUp([
                NSMenuItem.heading(Preferences.shared.saveFolder.path),
                ActionItem("Choose Another Folder…") { Exporter.chooseFolder { self?.refresh() } },
            ], under: button)
        }
        shadows.onChange = { Preferences.shared.windowShadow = $0 }
        add("Saving", [
            SettingRow("Kind of file", control: format),
            SettingRow("Folder", control: folder),
            SettingRow("Shadow around a window", detail: "A captured window keeps a soft shadow", control: shadows),
        ])

        keep.action = { [weak self] button in
            Make.popUp(Preferences.historyChoices.map { count in
                ActionItem("\(count) captures", checked: Preferences.shared.historyLimit == count) {
                    Preferences.shared.historyLimit = count
                    Library.shared.trim()
                    NotificationCenter.default.post(name: Library.changed, object: nil)
                    self?.refresh()
                }
            }, under: button)
        }
        clearAll.action = { [weak self] in self?.confirmClear() }
        let history = SettingRow("Keep the last", control: keep)
        let space = SettingRow("On this Mac", control: clearAll)
        historyRow = space
        add("History", [history, space])

        // What macOS has been asked, and what it said. Each button asks only when pressed.
        let folderLine = SettingRow("Desktop folder", detail: "To save captures there", control: folderAccess)
        folderRow = folderLine
        add("Permissions", [SettingRow("Screen recording", detail: "To take a capture", control: screenAccess), folderLine])
        screenAccess.onChange = { [weak self] in self?.needsLayout = true }
        folderAccess.onChange = { [weak self] in self?.refresh() }

        login.onChange = { [weak self] on in
            if LoginItem.state == .needsApproval { LoginItem.openSystemSettings() } else { LoginItem.set(on) }
            self?.refresh()
        }
        updates.onChange = { Preferences.shared.checksForUpdates = $0 }
        check.action = { Updates.check(byHand: true) }
        let strip = FlippedView(frame: CGRect(x: 0, y: 0, width: CGFloat(Accent.allCases.count) * 26 - 4, height: 22))
        for (index, accent) in Accent.allCases.enumerated() {
            let swatch = Swatchlike(accent)
            swatch.frame.origin = CGPoint(x: CGFloat(index) * 26, y: 0)
            swatch.action = { [weak self] in
                Preferences.shared.accent = accent
                NotificationCenter.default.post(name: .lookChanged, object: nil)
                Updates.accentChanged()
                self?.refresh()
            }
            colours[accent] = swatch
            strip.addSubview(swatch)
        }
        let loginLine = SettingRow("Open at login", control: login)
        loginRow = loginLine
        menuBar.onChange = { on in
            Preferences.shared.showsMenuBarIcon = on
            StatusItemController.shared.apply()
        }
        let menuBarLine = SettingRow("Show in the menu bar", detail: "Without it, open Dotsnap again for its window", control: menuBar)
        let colourLine = SettingRow("Colour", control: strip)
        colourRow = colourLine
        add("Dotsnap", [loginLine, menuBarLine, colourLine, SettingRow("Look for updates daily", control: updates), SettingRow("Updates", control: check)])

        NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The small copies may be written after the captures they are of, so the room is counted again.
        Library.shared.watchFiles { [weak self] in
            if self?.isHidden == false { self?.measureRoom() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func add(_ heading: String, _ rows: [SettingRow]) {
        let label = Make.label(heading.uppercased(), size: 10, weight: .semibold, color: Look.tertiary)
        let card = CardView()
        rows.forEach { card.addSubview($0) }
        rows.last?.ruled = false
        page.addSubview(label)
        page.addSubview(card)
        groups.append((label, card, rows))
    }

    func refresh() {
        let preferences = Preferences.shared
        copies.isOn = preferences.copiesAfterCapture
        saves.isOn = preferences.savesAfterCapture
        card.isOn = preferences.showsCard
        shadows.isOn = preferences.windowShadow
        updates.isOn = preferences.checksForUpdates
        menuBar.isOn = preferences.showsMenuBarIcon
        format.title = preferences.format.title
        folder.title = Exporter.folderWords(preferences.saveFolder)
        keep.title = "\(preferences.historyLimit) captures"
        sayRoom()
        measureRoom()
        clearAll.isEnabled = !Library.shared.shots.isEmpty
        let state = LoginItem.state
        login.isOn = state != .off
        loginRow?.detail.stringValue = state == .needsApproval ? "Waiting to be allowed in System Settings" : ""
        for (accent, swatch) in colours { swatch.isOn = preferences.accent == accent }
        screenAccess.refresh()
        folderAccess.refresh()
        if let name = FolderAccess.name {
            folderRow?.name.stringValue = "\(name) folder"
            folderRow?.detail.stringValue = "To save captures there"
        } else {
            folderRow?.name.stringValue = "Save folder"
            folderRow?.detail.stringValue = "This folder needs no permission"
        }
        for (mode, field) in fields {
            field.redraw()
            let standing = Hotkeys.standing[mode] ?? Hotkeys.Standing.none
            shortcutRows[mode]?.detail.stringValue = standing == .taken ? "Another app has these keys" : (mode == .area ? "Space switches to a window" : "")
            shortcutRows[mode]?.detail.textColor = (standing == .taken ? Look.red : Look.secondary).ns()
            shortcutRows[mode]?.needsLayout = true
        }
        groups.forEach { group in group.rows.forEach { $0.needsLayout = true } }
        needsLayout = true
    }

    /// Says how many captures are kept, and the room they take once that is known for these very captures.
    private func sayRoom() {
        let kept = Library.shared.shots.map(\.id)
        var words = kept.isEmpty ? "Nothing kept yet" : "\(kept.count) \(kept.count == 1 ? "capture" : "captures")"
        if !kept.isEmpty, let room, room.kept == kept { words += ", \(Words.size(room.bytes))" }
        historyRow?.name.stringValue = words
    }

    /// Asks for the room again. The answer goes with the captures it was asked for: one that comes after the
    /// history has changed is not shown.
    private func measureRoom() {
        let kept = Library.shared.shots.map(\.id)
        Library.shared.measure { [weak self] bytes in
            self?.room = (kept, bytes)
            self?.sayRoom()
        }
    }

    /// Asks before every kept capture goes. Saved files are not touched.
    func confirmClear() {
        guard App.scratchHome == nil else {
            Library.shared.clear()
            refresh()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Clear the history?"
        alert.informativeText = "Every capture Dotsnap has kept goes. Files you saved stay where they are."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] answer in
            if answer == .alertFirstButtonReturn {
                Library.shared.clear()
                self?.refresh()
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        title.frame = CGRect(x: inset + 4, y: 14, width: 300, height: 26)
        version.frame = CGRect(x: inset + 5, y: 43, width: 300, height: 17)
        done.frame = CGRect(x: bounds.width - inset - done.fitting, y: 20, width: done.fitting, height: QuietButton.height)
        scroll.frame = CGRect(x: 0, y: 76, width: bounds.width, height: max(bounds.height - 76, 0))
        // Two columns of cards where there is room, one where there is not.
        let two = bounds.width >= 720
        let gap: CGFloat = 16
        let column = two ? ((bounds.width - inset * 2 - gap) / 2).rounded(.down) : bounds.width - inset * 2
        var heights: [CGFloat] = [0, 0]
        for (index, group) in groups.enumerated() {
            let side = two ? (index == 1 || index >= 4 ? 1 : 0) : 0
            let x = inset + CGFloat(side) * (column + gap)
            var y = heights[side]
            group.heading.frame = CGRect(x: x + 6, y: y + 4, width: column - 12, height: 13)
            y += 24
            let tall = CGFloat(group.rows.count) * SettingRow.height
            group.card.frame = CGRect(x: x, y: y, width: column, height: tall)
            for (line, row) in group.rows.enumerated() {
                row.frame = CGRect(x: 0, y: CGFloat(line) * SettingRow.height, width: column, height: SettingRow.height)
            }
            heights[side] = y + tall + 22
        }
        page.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(heights.max() ?? 0, scroll.frame.height))
    }
}
