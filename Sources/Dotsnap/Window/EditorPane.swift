import AppKit

/// A square button of the tool bar with a symbol: lit while its tool is chosen.
final class ToolButton: NSView {
    var action: (() -> Void)?
    var isOn = false { didSet { if isOn != oldValue { redraw() } } }
    let symbol: String
    private let glyph = CALayer.plain()
    private var hovering = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    static let side: CGFloat = 30

    init(symbol: String, help: String, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.cornerRadius = 8
        glyph.contentsGravity = .center
        layer?.addSublayer(glyph)
        toolTip = help
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(help)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        withoutAnimation { glyph.frame = bounds }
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
    override func mouseDown(with event: NSEvent) { action?() }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }

    private func redraw() {
        let scale = dotScale
        setAccessibilityValue(isOn ? "chosen" : "")
        withoutAnimation {
            layer?.backgroundColor = isOn ? Look.accent.cg(0.2) : (hovering ? Look.buttonHover.cg() : nil)
            glyph.contentsScale = scale
            glyph.contents = NSImage.symbol(symbol, pointSize: 13, weight: .semibold, color: (isOn ? Look.accent : (hovering ? Look.text : Look.secondary.mixed(with: .white, 0.25))).ns(), scale: scale)
        }
    }
}

/// A round patch of one of the colours marks are drawn in.
final class Swatch: NSView {
    var action: (() -> Void)?
    var isOn = false { didSet { if isOn != oldValue { redraw() } } }
    var isEnabled = true { didSet { layer?.opacity = isEnabled ? 1 : 0.3 } }
    let ink: Ink
    private let disc = CALayer.plain()
    private let ring = CALayer.plain()

    static let side: CGFloat = 22

    init(_ ink: Ink, action: (() -> Void)? = nil) {
        self.ink = ink
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.addSublayer(ring)
        layer?.addSublayer(disc)
        toolTip = ink.title
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(ink.title)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { if isEnabled { action?() } }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        action?()
        return true
    }

    override func layout() {
        super.layout()
        redraw()
    }

    private func redraw() {
        withoutAnimation {
            ring.frame = bounds
            ring.cornerRadius = bounds.height / 2
            ring.borderWidth = 2
            ring.borderColor = isOn ? Look.text.cg() : RGB.white.cg(0)
            disc.frame = bounds.insetBy(dx: 4, dy: 4)
            disc.cornerRadius = disc.bounds.height / 2
            disc.backgroundColor = ink.rgb.cg()
            disc.borderWidth = ink == .black ? 1 : 0
            disc.borderColor = RGB.white.cg(0.3)
        }
    }
}

/// One of three sizes: a dot as big as the stroke it stands for.
final class WeightButton: NSView {
    var action: (() -> Void)?
    var isOn = false { didSet { if isOn != oldValue { redraw() } } }
    let weight: Int
    private let dot = CALayer.plain()

    init(_ weight: Int, action: (() -> Void)? = nil) {
        self.weight = weight
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 26, height: ToolButton.side))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.addSublayer(dot)
        let name = ["Thin", "Medium", "Thick"][weight - 1]
        toolTip = name
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { action?() }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }

    override func layout() {
        super.layout()
        redraw()
    }

    private func redraw() {
        let side: CGFloat = [5, 8, 12][weight - 1]
        withoutAnimation {
            layer?.backgroundColor = isOn ? Look.accent.cg(0.2) : nil
            dot.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            dot.cornerRadius = side / 2
            dot.backgroundColor = (isOn ? Look.accent : Look.secondary).cg()
        }
    }
}

/// A grip a capture is dragged out of the window by, as a file.
final class DragGrip: NSView {
    var onDrag: ((NSEvent) -> Void)?
    private let glyph = CALayer.plain()
    private var down: CGPoint?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 30, height: QuietButton.height))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = Look.button.cg()
        glyph.contentsGravity = .center
        layer?.addSublayer(glyph)
        toolTip = "Drag the picture out of here, into any app or folder"
        setAccessibilityRole(.image)
        setAccessibilityLabel("Drag the picture out")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        withoutAnimation {
            glyph.frame = bounds
            glyph.contentsScale = dotScale
            glyph.contents = NSImage.symbol("hand.draw.fill", pointSize: 11.5, weight: .semibold, color: Look.secondary.mixed(with: .white, 0.25).ns(), scale: dotScale)
        }
    }

    override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let from = down else { return }
        let now = convert(event.locationInWindow, from: nil)
        guard hypot(now.x - from.x, now.y - from.y) > 3 else { return }
        down = nil
        onDrag?(event)
    }

    override func mouseUp(with event: NSEvent) { down = nil }
}

/// One capture: what it is, the tools, the picture, and what to do with it.
@MainActor
final class EditorPane: FlippedView {
    let canvas = CanvasView()
    private(set) var editor: Editor?

    private let title = Make.label(size: 20, weight: .semibold, color: Look.text)
    private let facts = Make.label(size: 12.5, color: Look.secondary)
    let status = DotDisplayView(columns: 78, pitch: 2, align: .right)
    let copy = PillButton("Copy")
    let save = QuietButton("Save", help: "Save to the folder chosen in Settings")
    let pin = QuietButton("Pin", help: "Keep the picture floating above every window")
    let grip = DragGrip()
    let more = RoundButton(symbol: "ellipsis", help: "More")
    private let bar = CardView()
    private(set) var tools: [Tool: ToolButton] = [:]
    private(set) var swatches: [Ink: Swatch] = [:]
    private(set) var weights: [WeightButton] = []
    let style = MenuButton("Pixelate")
    let undo = RoundButton(symbol: "arrow.uturn.backward", help: "Undo")
    let redo = RoundButton(symbol: "arrow.uturn.forward", help: "Redo")
    private let dividers = [CALayer.plain(), CALayer.plain()]
    let hint = Make.label(size: 12, color: Look.secondary)
    let apply = PillButton("Crop")
    let reset = QuietButton("Whole Picture")
    /// The size on show while it is larger than fits. A click shows the whole picture again.
    let zoomed = QuietButton("100%", help: "Show the whole picture again")
    private var flash: DispatchWorkItem?
    private(set) var lastSaved: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        status.display.unlit = nil
        for view in [title, facts, status, copy, save, pin, grip, more, bar, canvas, hint, apply, reset, zoomed] as [NSView] { addSubview(view) }
        zoomed.isHidden = true
        zoomed.action = { [weak self] in self?.canvas.showAll() }
        canvas.onZoom = { [weak self] in self?.refresh() }
        for tool in Tool.allCases {
            let button = ToolButton(symbol: tool.symbol, help: "\(tool.title)  (\(String(tool.key).uppercased()))") { [weak self] in
                self?.canvas.endTyping(keep: true)
                self?.editor?.tool = tool
            }
            tools[tool] = button
            bar.addSubview(button)
        }
        for ink in Ink.allCases {
            let swatch = Swatch(ink) { [weak self] in self?.editor?.ink = ink }
            swatches[ink] = swatch
            bar.addSubview(swatch)
        }
        for weight in 1...3 {
            let button = WeightButton(weight) { [weak self] in self?.editor?.weight = weight }
            weights.append(button)
            bar.addSubview(button)
        }
        style.action = { [weak self] button in
            guard let self, let editor = self.editor else { return }
            Make.popUp(Mark.HideStyle.allCases.map { style in
                ActionItem(style.title, checked: editor.hideStyle == style) { editor.hideStyle = style }
            }, under: button)
        }
        undo.action = { [weak self] in self?.canvas.undo(nil) }
        redo.action = { [weak self] in self?.canvas.redo(nil) }
        for view in [style, undo, redo] as [NSView] { bar.addSubview(view) }
        for divider in dividers {
            divider.backgroundColor = RGB.white.cg(0.09)
            bar.layer?.addSublayer(divider)
        }
        copy.action = { [weak self] in self?.copyPicture() }
        save.action = { [weak self] in self?.savePicture(nil) }
        pin.action = { [weak self] in self?.pinPicture() }
        more.action = { [weak self] in self?.showMore() }
        more.pointSize = 11
        grip.onDrag = { [weak self] event in
            guard let self, let id = self.editor?.shot.id else { return }
            self.canvas.endTyping(keep: true)
            DragSource.shared.begin(id, from: self.grip, frame: self.grip.bounds, event: event)
        }
        apply.action = { [weak self] in self?.editor?.applyCrop() }
        reset.action = { [weak self] in
            guard let self, let editor = self.editor else { return }
            editor.cropDraft = editor.shot.full
            self.canvas.redraw()
        }
        canvas.onChange = { [weak self] in self?.refresh() }
        canvas.onCopy = { [weak self] in self?.copyPicture() }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows a capture. The same one again keeps its tool, its chosen mark and its way back.
    func show(_ shot: Shot?) {
        guard let shot else {
            editor = nil
            canvas.editor = nil
            return
        }
        // Another capture, or this one changed from outside the editor.
        if editor?.shot.id != shot.id || (editor?.shot != shot && !canvas.isBusy) {
            canvas.endTyping(keep: true)
            guard let picture = Library.shared.picture(shot.id), let veil = Library.shared.veil(shot.id) else { return }
            let editor = Editor(shot: shot, picture: picture, veil: veil)
            self.editor = editor
            canvas.editor = editor
            lastSaved = nil
        }
        refresh()
    }

    /// The line under the name: when, and from which kind of screen. The size is in the dots beside it.
    static func facts(for shot: Shot, now: Date = Date()) -> String {
        var parts = [ShotWords.when(shot.date, now: now)]
        if shot.mode == .window, !shot.source.isEmpty { parts.insert("Window", at: 0) }
        if shot.scale > 1 { parts.append("Retina") }
        if shot.crop != nil { parts.append("cropped") }
        return parts.joined(separator: "  ·  ")
    }

    func refresh() {
        guard let editor else { return }
        let shot = editor.shot
        title.stringValue = shot.title
        facts.stringValue = Self.facts(for: shot)
        for (tool, button) in tools { button.isOn = editor.tool == tool }
        let inked = editor.tool.usesInk || (editor.chosenMark.map { $0.kind != .hide } ?? false)
        // A hidden part has no colour: the way of hiding takes the colours' place.
        let hiding = editor.tool == .hide || editor.chosenMark?.kind == .hide
        for (ink, swatch) in swatches {
            swatch.isOn = editor.ink == ink && inked
            swatch.isEnabled = inked
            swatch.isHidden = hiding
        }
        for button in weights { button.isOn = editor.weight == button.weight }
        style.isHidden = !hiding
        style.title = editor.hideStyle.title
        undo.layer?.opacity = editor.canUndo ? 1 : 0.35
        redo.layer?.opacity = editor.canRedo ? 1 : 0.35
        let cropping = editor.tool == .crop
        apply.isHidden = !cropping
        reset.isHidden = !cropping
        let closer = canvas.isZoomed
        zoomed.isHidden = !closer
        zoomed.title = "\(canvas.percent)%"
        if canvas.isTyping {
            hint.stringValue = "Return finishes. Shift and Return starts a new line."
        } else if closer, editor.tool != .crop {
            // Shown larger than fits, the line says how to get around: the tool's own words were read before.
            hint.stringValue = editor.tool == .select ? "Drag the picture to move around it. Scroll to see more or less of it." : "Hold Space and drag to move around the picture."
        } else {
            hint.stringValue = editor.tool.hint
        }
        if flash == nil { status.set(shot.sizeWords, lit: Look.accent) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        let width = bounds.width
        // The name and the facts, and to their right what can be done with the picture.
        var x = width - inset
        x -= 24; more.frame = CGRect(x: x, y: 21, width: 24, height: 24)
        x -= 8 + grip.frame.width; grip.frame.origin = CGPoint(x: x, y: 20)
        x -= 8 + pin.fitting; pin.frame = CGRect(x: x, y: 20, width: pin.fitting, height: QuietButton.height)
        x -= 8 + save.fitting; save.frame = CGRect(x: x, y: 20, width: save.fitting, height: QuietButton.height)
        x -= 8 + copy.fitting; copy.frame = CGRect(x: x, y: 20, width: copy.fitting, height: PillButton.height)
        title.frame = CGRect(x: inset + 4, y: 14, width: max(x - inset - 150, 80), height: 26)
        facts.frame = CGRect(x: inset + 5, y: 43, width: max(x - inset - 20, 80), height: 17)
        status.frame = CGRect(x: x - 16 - status.display.size.width, y: 26, width: status.display.size.width, height: status.display.size.height)
        status.isHidden = status.frame.minX < title.frame.minX + 160

        // The tool bar: tools, colours, sizes, and the way back at the far end.
        bar.frame = CGRect(x: inset, y: 76, width: width - inset * 2, height: 46)
        var at: CGFloat = 8
        for tool in Tool.allCases {
            tools[tool]?.frame = CGRect(x: at, y: 8, width: ToolButton.side, height: ToolButton.side)
            at += ToolButton.side + 4
        }
        at += 6
        withoutAnimation { dividers[0].frame = CGRect(x: at, y: 12, width: 1, height: 22) }
        at += 11
        style.frame = CGRect(x: at, y: 11, width: style.fitting, height: MenuButton.height)
        for ink in Ink.allCases {
            swatches[ink]?.frame = CGRect(x: at, y: 12, width: Swatch.side, height: Swatch.side)
            at += Swatch.side + 3
        }
        at += 6
        withoutAnimation { dividers[1].frame = CGRect(x: at, y: 12, width: 1, height: 22) }
        at += 9
        for button in weights {
            button.frame = CGRect(x: at, y: 8, width: 26, height: ToolButton.side)
            at += 28
        }
        at += 8
        redo.frame = CGRect(x: bar.bounds.width - 12 - 22, y: 12, width: 22, height: 22)
        undo.frame = CGRect(x: redo.frame.minX - 6 - 22, y: 12, width: 22, height: 22)

        // The picture, and under it what the tool does.
        let foot: CGFloat = 46
        canvas.frame = CGRect(x: inset, y: 134, width: width - inset * 2, height: max(bounds.height - 134 - foot, 40))
        var right = width - inset
        if !zoomed.isHidden {
            right -= zoomed.fitting; zoomed.frame = CGRect(x: right, y: bounds.height - foot + 10, width: zoomed.fitting, height: QuietButton.height)
            right -= 8
        }
        if !apply.isHidden {
            right -= apply.fitting; apply.frame = CGRect(x: right, y: bounds.height - foot + 10, width: apply.fitting, height: PillButton.height)
            right -= 8 + reset.fitting; reset.frame = CGRect(x: right, y: bounds.height - foot + 10, width: reset.fitting, height: QuietButton.height)
            right -= 12
        }
        hint.frame = CGRect(x: inset + 5, y: bounds.height - foot + 14, width: max(right - inset - 5, 40), height: 17)
    }

    // MARK: What is done with the picture

    /// Lights a word in the display for a moment, then goes back to the picture's size.
    func say(_ word: String) {
        flash?.cancel()
        status.set(word, lit: Look.accent)
        let back = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.flash = nil
            self.refresh()
        }
        flash = back
        if Look.still { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: back)
    }

    func copyPicture() {
        guard let editor else { return }
        canvas.endTyping(keep: true)
        guard let image = editor.rendered() else { return }
        say(Clipboard.copy(image, scale: editor.shot.scale) ? "COPIED" : "NOT COPIED")
    }

    func savePicture(_ format: FileFormat?) {
        guard let editor else { return }
        canvas.endTyping(keep: true)
        let id = editor.shot.id
        Exporter.save(id, format: format) { [weak self] result in
            guard let self else { return }
            // Another capture may be open by now: the word and the file are not about that one.
            let isOpen = Library.shared.selected == id
            switch result {
            case .success(let file):
                guard isOpen else { return }
                self.lastSaved = file
                self.say("SAVED")
            case .failure(let failure):
                if isOpen { self.say("NOT SAVED") }
                Exporter.report(failure, on: self.window)
            }
        }
    }

    func pinPicture() {
        guard let editor else { return }
        canvas.endTyping(keep: true)
        PinController.shared.pin(editor.shot.id)
        say("PINNED")
    }

    func moreItems() -> [NSMenuItem] {
        guard let editor else { return [] }
        let other: FileFormat = Preferences.shared.format == .png ? .jpeg : .png
        var items: [NSMenuItem] = [
            ActionItem("Save as \(other.title)") { [weak self] in self?.savePicture(other) },
            ActionItem("Show Saved File in Finder", enabled: lastSaved != nil) { [weak self] in
                if let file = self?.lastSaved { Exporter.reveal(file) }
            },
            .separator(),
            ActionItem("Take All Marks Off", enabled: !editor.shot.marks.isEmpty) { editor.clearMarks() },
            ActionItem("Show the Whole Picture Again", enabled: editor.shot.crop != nil) {
                editor.tool = .crop
                editor.cropDraft = editor.shot.full
                editor.applyCrop()
            },
            .separator(),
        ]
        items.append(ActionItem("Delete Capture") { Library.shared.remove(editor.shot.id) })
        return items
    }

    private func showMore() {
        Make.popUp(moreItems(), under: more)
    }
}
