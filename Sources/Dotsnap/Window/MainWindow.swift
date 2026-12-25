import AppKit

/// The captures down the left side, newest first, and the way to take a new one.
@MainActor
final class Sidebar: FlippedView {
    static let width: CGFloat = 244
    static let rowHeight: CGFloat = 60
    static let top: CGFloat = 52

    final class Row: FlippedView {
        let id: String
        let thumb = CALayer.plain()
        let name = Make.label(size: 13, weight: .medium, color: Look.label)
        let facts = Make.label(size: 11, color: Look.secondary)
        var onClick: (() -> Void)?
        var onMenu: ((NSEvent) -> Void)?
        var onDrag: ((NSEvent) -> Void)?
        /// The small picture. Without one the row shows a plain well.
        var picture: CGImage? {
            didSet { if picture !== oldValue { withoutAnimation { thumb.contents = picture } } }
        }
        var selected = false { didSet { layer?.backgroundColor = selected ? Look.button.cg() : nil } }
        private var down: CGPoint?

        init(id: String) {
            self.id = id
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 10
            thumb.cornerRadius = 5
            thumb.masksToBounds = true
            thumb.contentsGravity = .resizeAspectFill
            thumb.backgroundColor = Look.well.cg()
            thumb.borderWidth = 1
            thumb.borderColor = RGB.white.cg(0.1)
            layer?.addSublayer(thumb)
            addSubview(name)
            addSubview(facts)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { fatalError() }

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { onMenu?(event); return }
            down = convert(event.locationInWindow, from: nil)
            onClick?()
        }

        /// Pulled a little way, a row is being dragged out as a file.
        override func mouseDragged(with event: NSEvent) {
            guard let from = down else { return }
            let now = convert(event.locationInWindow, from: nil)
            guard hypot(now.x - from.x, now.y - from.y) > 5 else { return }
            down = nil
            onDrag?(event)
        }

        override func mouseUp(with event: NSEvent) { down = nil }
        override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
        override func accessibilityPerformPress() -> Bool {
            onClick?()
            return true
        }

        var thumbFrame: CGRect { CGRect(x: 10, y: 9, width: 62, height: 42) }

        override func layout() {
            super.layout()
            withoutAnimation {
                thumb.frame = thumbFrame
                thumb.contentsScale = dotScale
            }
            name.frame = CGRect(x: 84, y: 13, width: bounds.width - 94, height: 17)
            facts.frame = CGRect(x: 84, y: 31, width: bounds.width - 94, height: 15)
        }
    }

    private let heading = Make.label("CAPTURES", size: 10, weight: .semibold, color: Look.tertiary)
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let none = Make.label("Captures show up here.", size: 12, color: Look.tertiary)
    private(set) var rows: [Row] = []
    let new = MenuButton("New Capture")
    let settings = RoundButton(symbol: "gearshape.fill", help: "Settings")
    var onSettings: () -> Void = {}
    var onChoose: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        new.action = { [weak self] _ in self?.showNew() }
        settings.pointSize = 11
        settings.action = { [weak self] in self?.onSettings() }
        for view in [heading, scroll, none, new, settings] as [NSView] { addSubview(view) }
        NotificationCenter.default.addObserver(forName: Library.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: Library.thumbMade, object: nil, queue: .main) { [weak self] note in
            let id = note.object as? String
            MainActor.assumeIsolated {
                guard let row = self?.rows.first(where: { $0.id == id }) else { return }
                row.picture = Library.shared.thumbAtOnce(row.id)
            }
        }
        // Scrolled to other rows, theirs come first.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.askForMissing() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The small line under a capture's name: when it was taken.
    static func facts(for shot: Shot, now: Date = Date(), with formats: ShotWords.Formats = .init()) -> String {
        ShotWords.when(shot.date, now: now, with: formats)
    }

    func refresh() {
        let library = Library.shared
        if rows.map(\.id) != library.shots.map(\.id) {
            // A row belongs to one capture for good. Those that stay are kept, whatever comes or goes around them.
            let there = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            rows = library.shots.map { there[$0.id] ?? row(for: $0.id) }
            list.subviews = rows
        }
        let formats = ShotWords.Formats()
        for (row, shot) in zip(rows, library.shots) {
            row.selected = shot.id == library.selected
            let facts = Self.facts(for: shot, with: formats)
            if row.name.stringValue != shot.title || row.facts.stringValue != facts {
                row.name.stringValue = shot.title
                row.facts.stringValue = facts
                row.setAccessibilityLabel("\(shot.title), \(facts)")
            }
            row.picture = library.thumbAtOnce(shot.id)
        }
        askForMissing()
        none.isHidden = !rows.isEmpty
        needsLayout = true
    }

    private func row(for id: String) -> Row {
        let row = Row(id: id)
        row.onClick = { [weak self] in
            Library.shared.selected = id
            self?.onChoose()
        }
        row.onMenu = { [weak self, weak row] event in
            guard let self, let row else { return }
            NSMenu.popUpContextMenu(self.menu(for: id), with: event, for: row)
        }
        row.onDrag = { [weak row] event in
            guard let row else { return }
            DragSource.shared.begin(id, from: row, frame: row.thumbFrame, event: event)
        }
        return row
    }

    /// Asks for the small pictures that are not there yet, those of the rows in view first.
    private func askForMissing() {
        let missing = rows.indices.filter { rows[$0].picture == nil }
        guard !missing.isEmpty else { return }
        let seen = scroll.documentVisibleRect
        let inView = missing.filter { Self.place($0, width: bounds.width).intersects(seen) }
        Library.shared.makeThumbs((inView + missing.filter { !inView.contains($0) }).map { rows[$0].id })
    }

    private static func place(_ index: Int, width: CGFloat) -> CGRect {
        CGRect(x: 8, y: CGFloat(index) * (rowHeight + 2), width: width - 16, height: rowHeight)
    }

    override func layout() {
        super.layout()
        heading.frame = CGRect(x: 20, y: Self.top, width: bounds.width - 40, height: 13)
        none.frame = CGRect(x: 20, y: Self.top + 30, width: bounds.width - 40, height: 16)
        let newWidth = min(new.fitting, bounds.width - 60)
        new.frame = CGRect(x: 12, y: bounds.height - 14 - MenuButton.height, width: newWidth, height: MenuButton.height)
        settings.frame = CGRect(x: bounds.width - 12 - 24, y: bounds.height - 14 - 24, width: 24, height: 24)
        scroll.frame = CGRect(x: 0, y: Self.top + 22, width: bounds.width, height: max(new.frame.minY - 12 - Self.top - 22, 0))
        for (index, row) in rows.enumerated() {
            row.frame = Self.place(index, width: bounds.width)
        }
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(CGFloat(rows.count) * (Self.rowHeight + 2), scroll.frame.height))
    }

    /// The ways to capture, each with its shortcut beside it.
    static func newItems(delay: TimeInterval = 0.35) -> [NSMenuItem] {
        CaptureMode.allCases.map { mode in
            let item = ActionItem(mode.title, symbol: mode.symbol) { Capturer.start(mode, delay: delay) }
            if let shortcut = Hotkeys.shortcut(for: mode), let key = shortcut.menuKey {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = shortcut.modifiers
            }
            return item
        }
    }

    private func showNew() {
        Make.popUp(Self.newItems(), under: new)
    }

    func menu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Copy") { Clipboard.copy(id) })
        menu.addItem(ActionItem("Save") { _ = Exporter.save(id) })
        menu.addItem(ActionItem("Pin") { PinController.shared.pin(id) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Delete") { Library.shared.remove(id) })
        return menu
    }
}

/// The window's whole content: the captures on the left, the chosen one on the right.
@MainActor
final class RootView: FlippedView {
    enum Pane: Equatable {
        case capture, settings, permission, welcome
    }

    let sidebar = Sidebar()
    let editor = EditorPane()
    let empty = EmptyPane()
    let settings = SettingsPane()
    let permission = PermissionPane()
    let welcome = WelcomePane()
    private let edge = CALayer.plain()
    private(set) var pane: Pane = .capture

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.card.cg()
        for view in [sidebar, editor, empty, settings, permission, welcome] as [NSView] { addSubview(view) }
        edge.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(edge)
        sidebar.onSettings = { [weak self] in
            guard let self else { return }
            self.show(self.pane == .settings ? .capture : .settings)
        }
        sidebar.onChoose = { [weak self] in self?.show(.capture) }
        settings.onDone = { [weak self] in self?.show(.capture) }
        permission.onDone = { [weak self] in self?.show(.capture) }
        welcome.onDone = { [weak self] in
            Preferences.shared.welcomed = true
            self?.show(.capture)
        }
        NotificationCenter.default.addObserver(forName: Library.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    // The window opens with nothing chosen for typing.
    override var acceptsFirstResponder: Bool { true }

    func show(_ pane: Pane) {
        self.pane = pane
        refresh()
    }

    func refresh() {
        let library = Library.shared
        let chosen = library.shot(library.selected)
        sidebar.settings.isOn = pane == .settings
        settings.isHidden = pane != .settings
        permission.isHidden = pane != .permission
        welcome.isHidden = pane != .welcome
        editor.isHidden = pane != .capture || chosen == nil
        empty.isHidden = pane != .capture || chosen != nil
        if !editor.isHidden { editor.show(chosen) }
        if !settings.isHidden { settings.refresh() }
        if !empty.isHidden { empty.refresh() }
        if !permission.isHidden { permission.refresh() }
        if !welcome.isHidden { welcome.refresh() }
    }

    override func layout() {
        super.layout()
        sidebar.frame = CGRect(x: 0, y: 0, width: Sidebar.width, height: bounds.height)
        let rest = CGRect(x: Sidebar.width, y: 0, width: bounds.width - Sidebar.width, height: bounds.height)
        for view in [editor, empty, settings, permission, welcome] as [NSView] { view.frame = rest }
        withoutAnimation {
            edge.frame = CGRect(x: Sidebar.width - 1, y: 0, width: 1, height: bounds.height)
            edge.zPosition = 10
        }
    }
}

/// A window that stays where it is put, even far off screen, for runs that must never show on the display.
final class StudioWindow: NSWindow {
    var pinned = false
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        pinned ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// The app's one window: made when first asked for, shown and closed after that.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    static let shared = MainWindow()

    let window: StudioWindow
    let root = RootView()

    /// In a scratch home the window stays far off screen: pictures come from the views themselves.
    static let offScreen = App.scratchHome != nil

    /// Debug: DOTSNAP_SIZE=900x620 sets the window's size for a picture.
    static let size: CGSize = {
        let parts = (App.environment["DOTSNAP_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : CGSize(width: 1180, height: 760)
    }()

    /// The smallest the window goes: the tool bar still has room for every tool.
    static let smallest = CGSize(width: 1000, height: 560)

    override init() {
        window = StudioWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        window.title = App.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = Look.card.ns()
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = Self.smallest
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = root
        window.initialFirstResponder = root
        window.delegate = self
        if Self.offScreen {
            window.pinned = true
            window.setFrameOrigin(CGPoint(x: -30000, y: -30000))
        } else {
            window.center()
            window.setFrameAutosaveName("DotsnapMain")
        }
    }

    var isOpen: Bool { window.isVisible }

    func show(_ pane: RootView.Pane? = nil) {
        if let pane { root.show(pane) }
        root.sidebar.refresh()
        root.refresh()
        if !window.isVisible { window.makeFirstResponder(root.editor.isHidden ? root : root.editor.canvas) }
        if Self.offScreen {
            window.orderFrontRegardless()
            return
        }
        // The app is in the Dock for as long as its window is open, and only in the menu bar after that.
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Opens the window on one capture, ready to be drawn on.
    func edit(_ id: String) {
        Library.shared.selected = id
        show(.capture)
        window.makeFirstResponder(root.editor.canvas)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        root.editor.canvas.endTyping(keep: true)
        guard !Self.offScreen else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}
