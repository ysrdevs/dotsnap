import AppKit

/// The picture being worked on, and everything the pointer does to it.
///
/// The whole picture is one layer whose contents are drawn again by `Render` whenever something changes, at
/// the size it is shown at. Nothing is drawn while nothing changes.
@MainActor
final class CanvasView: FlippedView, NSTextFieldDelegate {
    var editor: Editor? {
        didSet {
            endTyping(keep: true)
            ground = nil
            editor?.changed = { [weak self] in self?.editorChanged() }
            needsLayout = true
            redraw()
        }
    }
    /// Called when the tool, the chosen mark or the way back changes, so the tool bar can follow.
    var onChange: () -> Void = {}
    /// Called to copy the picture, by Command-C on the canvas.
    var onCopy: () -> Void = {}

    private let field = CALayer.plain()
    private let sheet = CALayer.plain()
    private var fieldKey = ""
    /// A copy of the untouched picture at the size it is shown at, so drawing it each time is a plain copy.
    private var ground: CGImage?
    private var groundKey = ""

    private enum Drag {
        case draw(String)
        case move(String, from: CGPoint, original: Mark)
        case handle(String, x: Int, y: Int)
        case cropNew(from: CGPoint)
        case cropMove(from: CGPoint, original: CGRect)
        case cropEdge(left: Bool, right: Bool, top: Bool, bottom: Bool, original: CGRect)
    }
    private var drag: Drag?
    private var typing: (field: NSTextField, mark: Mark, isNew: Bool)?

    static let margin: CGFloat = 28
    /// How close, in points, the pointer has to be to a handle or a thin mark.
    static let reach: CGFloat = 7

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg()
        layer?.cornerRadius = Look.cardRadius
        layer?.masksToBounds = true
        field.contentsGravity = .topLeft
        layer?.addSublayer(field)
        sheet.borderWidth = 1
        sheet.borderColor = RGB.white.cg(0.1)
        layer?.addSublayer(sheet)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Where things are

    /// The part of the picture that is shown: all of it while cropping, otherwise what is kept.
    var shown: CGRect {
        guard let editor else { return .zero }
        return editor.tool == .crop ? editor.shot.full : editor.shot.frame
    }

    /// How many points of the view a pixel of the picture takes. Never more than it took on the screen it
    /// came from: a capture is not shown larger than life.
    var zoom: CGFloat {
        guard let editor, shown.width > 0, shown.height > 0 else { return 1 }
        let room = CGSize(width: max(bounds.width - Self.margin * 2, 10), height: max(bounds.height - Self.margin * 2, 10))
        return min(room.width / shown.width, room.height / shown.height, 1 / editor.scale)
    }

    /// Where the shown part lies in the view.
    var sheetFrame: CGRect {
        let size = CGSize(width: (shown.width * zoom).rounded(), height: (shown.height * zoom).rounded())
        return CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    func toPicture(_ point: CGPoint) -> CGPoint {
        let frame = sheetFrame
        return CGPoint(x: (point.x - frame.minX) / zoom + shown.minX, y: (point.y - frame.minY) / zoom + shown.minY)
    }

    func toView(_ point: CGPoint) -> CGPoint {
        let frame = sheetFrame
        return CGPoint(x: (point.x - shown.minX) * zoom + frame.minX, y: (point.y - shown.minY) * zoom + frame.minY)
    }

    private var slack: CGFloat { Self.reach / zoom }

    // MARK: Drawing

    override func layout() {
        super.layout()
        let scale = dotScale
        let key = "\(bounds.size)|\(scale)"
        if key != fieldKey {
            fieldKey = key
            withoutAnimation {
                field.frame = bounds
                field.contentsScale = scale
                field.contents = Dots.field(size: bounds.size, pitch: 10, scale: scale, color: RGB.white.cg(0.04))
            }
        }
        placeField()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func editorChanged() {
        redraw()
        onChange()
    }

    /// The picture with its marks, and over them what belongs to the editing alone: the chosen mark's handles
    /// and the crop frame.
    func redraw() {
        guard let editor, bounds.width > 0 else {
            withoutAnimation { sheet.isHidden = true }
            return
        }
        let scale = dotScale
        let frame = sheetFrame
        let zoom = zoom
        let shown = shown
        // The untouched picture, shrunk once to the size on show.
        let wanted = "\(editor.shot.id)|\(zoom)|\(scale)"
        if wanted != groundKey || ground == nil {
            groundKey = wanted
            let full = editor.shot.full
            let size = CGSize(width: full.width * zoom, height: full.height * zoom)
            ground = zoom * scale >= 1 ? nil : Dots.bitmap(size: size, scale: scale) { context in
                context.interpolationQuality = .high
                Render.put(editor.picture, in: CGRect(origin: .zero, size: size), context)
            }
        }
        var shot = editor.shot
        // Words being typed are shown by the text field, not by the mark under it.
        if let typing { shot.marks.removeAll { $0.id == typing.mark.id } }
        let cropping = editor.tool == .crop
        if cropping { shot.crop = nil }
        let accent = Look.accent
        let image = Dots.bitmap(size: frame.size, scale: scale) { context in
            // The dots of the well show through a capture's clear parts, such as round window corners.
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -shown.minX, y: -shown.minY)
            Render.draw(shot, picture: ground ?? editor.picture, veil: editor.veil, in: context)
            let hair = 1 / zoom
            if cropping, let draft = editor.cropDraft {
                context.saveGState()
                context.addRect(shown)
                context.addRect(draft)
                context.setFillColor(RGB.black.cg(0.6))
                context.fillPath(using: .evenOdd)
                context.setStrokeColor(RGB.white.cg(0.95))
                context.setLineWidth(hair * 1.5)
                context.stroke(draft.insetBy(dx: -hair * 0.75, dy: -hair * 0.75))
                // Thirds, to compose by.
                context.setStrokeColor(RGB.white.cg(0.22))
                context.setLineWidth(hair)
                for part in [1.0, 2.0] {
                    let x = draft.minX + draft.width * part / 3, y = draft.minY + draft.height * part / 3
                    context.move(to: CGPoint(x: x, y: draft.minY)); context.addLine(to: CGPoint(x: x, y: draft.maxY))
                    context.move(to: CGPoint(x: draft.minX, y: y)); context.addLine(to: CGPoint(x: draft.maxX, y: y))
                }
                context.strokePath()
                // Corner brackets, where it is held.
                context.setStrokeColor(accent.cg())
                context.setLineWidth(hair * 3.5)
                context.setLineCap(.round)
                let arm = min(16 * hair, draft.width / 3, draft.height / 3)
                for (corner, dx, dy) in [(CGPoint(x: draft.minX, y: draft.minY), 1.0, 1.0), (CGPoint(x: draft.maxX, y: draft.minY), -1.0, 1.0), (CGPoint(x: draft.minX, y: draft.maxY), 1.0, -1.0), (CGPoint(x: draft.maxX, y: draft.maxY), -1.0, -1.0)] {
                    context.move(to: CGPoint(x: corner.x + arm * dx, y: corner.y))
                    context.addLine(to: corner)
                    context.addLine(to: CGPoint(x: corner.x, y: corner.y + arm * dy))
                }
                context.strokePath()
                context.restoreGState()
            }
            if !cropping, let mark = editor.chosenMark, self.typing == nil {
                context.saveGState()
                let outline = Render.bounds(mark, scale: editor.scale).insetBy(dx: -4 * hair, dy: -4 * hair)
                if !mark.isDragged || mark.isArea {
                    context.setStrokeColor(accent.cg(0.95))
                    context.setLineWidth(hair * 1.5)
                    context.setLineDash(phase: 0, lengths: [hair * 4, hair * 3])
                    context.stroke(mark.isArea ? mark.rect.insetBy(dx: -hair, dy: -hair) : outline)
                    context.setLineDash(phase: 0, lengths: [])
                }
                for handle in Render.handles(mark) {
                    let radius = 5 * hair
                    let disc = CGRect(x: handle.point.x - radius, y: handle.point.y - radius, width: radius * 2, height: radius * 2)
                    context.setShadow(offset: .zero, blur: 3 * scale, color: RGB.black.cg(0.5))
                    context.setFillColor(RGB.white.cg())
                    context.fillEllipse(in: disc)
                    context.setShadow(offset: .zero, blur: 0, color: nil)
                    context.setStrokeColor(accent.cg())
                    context.setLineWidth(hair * 2)
                    context.strokeEllipse(in: disc.insetBy(dx: hair, dy: hair))
                }
                context.restoreGState()
            }
        }
        withoutAnimation {
            sheet.isHidden = false
            sheet.frame = frame
            sheet.contentsScale = scale
            sheet.contents = image
        }
    }

    // MARK: The pointer

    private func constrained(_ point: CGPoint, from start: CGPoint, kind: Mark.Kind, shift: Bool) -> CGPoint {
        guard shift else { return point }
        let dx = point.x - start.x, dy = point.y - start.y
        if kind == .arrow || kind == .line {
            // The nearest of eight directions.
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(dx, dy)
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    private func handle(of mark: Mark, at point: CGPoint) -> (x: Int, y: Int)? {
        Render.handles(mark).first { hypot($0.point.x - point.x, $0.point.y - point.y) <= slack * 1.3 }.map { ($0.x, $0.y) }
    }

    /// The pointer went down at a point of the view. The mouse calls this, and so do the checks.
    func press(at viewPoint: CGPoint, clicks: Int = 1) {
        guard let editor else { return }
        if typing != nil {
            endTyping(keep: true)
            // A click away from the words only finishes them.
            if editor.tool == .text { return }
        }
        let point = toPicture(viewPoint)
        if editor.tool == .crop {
            pressCrop(at: point, clicks: clicks)
            return
        }
        // A handle of the chosen mark comes before everything under it.
        if let chosen = editor.chosenMark, let handle = handle(of: chosen, at: point) {
            drag = .handle(chosen.id, x: handle.x, y: handle.y)
            return
        }
        let under = editor.mark(at: point, slack: slack)
        switch editor.tool {
        case .select:
            if let under {
                editor.selected = under.id
                if clicks >= 2, under.kind == .text { beginTyping(under, isNew: false); return }
                drag = .move(under.id, from: point, original: under)
            } else {
                editor.selected = nil
            }
        case .text:
            if let under, under.kind == .text {
                editor.selected = under.id
                beginTyping(under, isNew: false)
            } else {
                var mark = editor.newMark(.text, at: point)
                // The click is where the first line's middle goes, as with a text cursor.
                mark.a.y -= Render.lineHeight(Render.textFont(mark, scale: editor.scale)) / 2
                mark.b = mark.a
                beginTyping(mark, isNew: true)
            }
        case .step:
            if let under, under.id == editor.selected {
                drag = .move(under.id, from: point, original: under)
            } else {
                let mark = editor.newMark(.step, at: point)
                editor.add(mark)
                editor.selected = mark.id
                drag = .move(mark.id, from: point, original: mark)
            }
        default:
            guard let kind = editor.tool.kind else { return }
            // The mark just drawn can be moved without changing tools.
            if let under, under.id == editor.selected {
                drag = .move(under.id, from: point, original: under)
                return
            }
            let mark = editor.newMark(kind, at: point)
            editor.add(mark)
            editor.selected = mark.id
            drag = .draw(mark.id)
        }
    }

    func drag(to viewPoint: CGPoint, shift: Bool = false) {
        guard let editor, let drag else { return }
        var point = toPicture(viewPoint)
        let full = editor.shot.full
        switch drag {
        case .draw(let id):
            guard var mark = editor.shot.marks.first(where: { $0.id == id }) else { return }
            point = constrained(point, from: mark.a, kind: mark.kind, shift: shift)
            mark.b = point
            editor.update(mark)
        case .move(_, let from, let original):
            var mark = original
            let dx = point.x - from.x, dy = point.y - from.y
            mark.a = CGPoint(x: original.a.x + dx, y: original.a.y + dy)
            mark.b = CGPoint(x: original.b.x + dx, y: original.b.y + dy)
            editor.update(mark)
        case .handle(let id, let x, let y):
            guard var mark = editor.shot.marks.first(where: { $0.id == id }) else { return }
            if mark.isArea {
                if x == 0 { mark.a.x = point.x } else { mark.b.x = point.x }
                if y == 0 { mark.a.y = point.y } else { mark.b.y = point.y }
            } else if x == 0 {
                mark.a = constrained(point, from: mark.b, kind: mark.kind, shift: shift)
            } else {
                mark.b = constrained(point, from: mark.a, kind: mark.kind, shift: shift)
            }
            editor.update(mark)
        case .cropNew(let from):
            let to = CGPoint(x: min(max(point.x, full.minX), full.maxX), y: min(max(point.y, full.minY), full.maxY))
            editor.cropDraft = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
            redraw()
        case .cropMove(let from, let original):
            var rect = original.offsetBy(dx: point.x - from.x, dy: point.y - from.y)
            rect.origin.x = min(max(rect.minX, full.minX), full.maxX - rect.width)
            rect.origin.y = min(max(rect.minY, full.minY), full.maxY - rect.height)
            editor.cropDraft = rect
            redraw()
        case .cropEdge(let left, let right, let top, let bottom, let original):
            var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
            let least = 8 * editor.scale
            if left { minX = min(max(point.x, full.minX), maxX - least) }
            if right { maxX = max(min(point.x, full.maxX), minX + least) }
            if top { minY = min(max(point.y, full.minY), maxY - least) }
            if bottom { maxY = max(min(point.y, full.maxY), minY + least) }
            editor.cropDraft = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            redraw()
        }
    }

    func release() {
        guard let editor, let drag else { return }
        self.drag = nil
        switch drag {
        case .draw(let id):
            // A drag too short to mean anything leaves nothing behind.
            if let mark = editor.shot.marks.first(where: { $0.id == id }), hypot(mark.b.x - mark.a.x, mark.b.y - mark.a.y) < 4 / zoom {
                editor.remove(id)
            }
            editor.commit()
        case .move, .handle:
            editor.commit()
        case .cropNew:
            if let draft = editor.cropDraft, draft.width < 8 * editor.scale || draft.height < 8 * editor.scale {
                editor.cropDraft = editor.shot.frame
            } else if let draft = editor.cropDraft {
                editor.cropDraft = draft.integral
            }
            redraw()
        case .cropMove, .cropEdge:
            if let draft = editor.cropDraft { editor.cropDraft = draft.integral.intersection(editor.shot.full) }
            redraw()
        }
        onChange()
    }

    private func pressCrop(at point: CGPoint, clicks: Int) {
        guard let editor, let draft = editor.cropDraft else { return }
        let near = slack * 1.6
        let left = abs(point.x - draft.minX) <= near, right = abs(point.x - draft.maxX) <= near
        let top = abs(point.y - draft.minY) <= near, bottom = abs(point.y - draft.maxY) <= near
        let withinX = point.x >= draft.minX - near && point.x <= draft.maxX + near
        let withinY = point.y >= draft.minY - near && point.y <= draft.maxY + near
        if (left || right) && withinY || (top || bottom) && withinX {
            drag = .cropEdge(left: left && withinY, right: right && withinY && !left, top: top && withinX, bottom: bottom && withinX && !top, original: draft)
        } else if draft.contains(point) {
            if clicks >= 2 { editor.applyCrop(); return }
            drag = .cropMove(from: point, original: draft)
        } else {
            drag = .cropNew(from: CGPoint(x: min(max(point.x, 0), editor.shot.full.maxX), y: min(max(point.y, 0), editor.shot.full.maxY)))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(at: convert(event.locationInWindow, from: nil), clicks: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        release()
    }

    // MARK: The keyboard

    /// Does what a key does. Returns false for a key the canvas has no use for.
    @discardableResult
    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard let editor else { return false }
        let plain = modifiers.intersection([.command, .control, .option]).isEmpty
        switch code {
        case 51, 117:
            guard let id = editor.selected else { return false }
            editor.remove(id)
            editor.commit()
            return true
        case 53:
            if editor.tool == .crop { editor.tool = .select } else if editor.selected != nil { editor.selected = nil } else { editor.tool = .select }
            return true
        case 36, 76:
            guard editor.tool == .crop else { return false }
            editor.applyCrop()
            return true
        case 123, 124, 125, 126:
            guard plain, var mark = editor.chosenMark else { return false }
            let step = (modifiers.contains(.shift) ? 10 : 1) * editor.scale
            let dx: CGFloat = code == 123 ? -step : (code == 124 ? step : 0)
            let dy: CGFloat = code == 126 ? -step : (code == 125 ? step : 0)
            mark.a.x += dx; mark.a.y += dy; mark.b.x += dx; mark.b.y += dy
            editor.update(mark)
            editor.commit()
            return true
        default:
            break
        }
        guard plain, let typed = characters.lowercased().first, let tool = Tool.allCases.first(where: { $0.key == typed }) else { return false }
        editor.tool = tool
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !key(event.charactersIgnoringModifiers ?? "", code: event.keyCode, modifiers: event.modifierFlags) {
            super.keyDown(with: event)
        }
    }

    @objc func undo(_ sender: Any?) { endTyping(keep: true); editor?.undo() }
    @objc func redo(_ sender: Any?) { endTyping(keep: true); editor?.redo() }
    @objc func copy(_ sender: Any?) { endTyping(keep: true); onCopy() }
    @objc func delete(_ sender: Any?) { key("", code: 51) }

    // MARK: Typing words

    var isTyping: Bool { typing != nil }
    /// A drag or words are under way: the picture is not to be swapped under them.
    var isBusy: Bool { typing != nil || drag != nil }

    private func beginTyping(_ mark: Mark, isNew: Bool) {
        guard let editor else { return }
        let input = NSTextField(string: mark.text)
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = .systemFont(ofSize: Render.pick(Render.textSizes, mark.weight) * editor.scale * zoom, weight: .bold)
        input.textColor = mark.ink.rgb.ns()
        input.cell?.wraps = false
        input.cell?.isScrollable = true
        input.cell?.usesSingleLineMode = false
        input.delegate = self
        input.placeholderAttributedString = NSAttributedString(string: "Text", attributes: [.font: input.font!, .foregroundColor: mark.ink.rgb.ns(0.45)])
        addSubview(input)
        typing = (input, mark, isNew)
        placeField()
        redraw()
        window?.makeFirstResponder(input)
        if let text = input.currentEditor() { text.selectedRange = NSRange(location: (input.stringValue as NSString).length, length: 0) }
    }

    private func placeField() {
        guard let typing else { return }
        let origin = toView(typing.mark.a)
        let size = typing.field.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: 10_000, height: 10_000)) ?? CGSize(width: 80, height: 24)
        // The text cell keeps two points to the left of its words.
        typing.field.frame = CGRect(x: origin.x - 2, y: origin.y, width: max(size.width + 24, 80), height: size.height)
    }

    func controlTextDidChange(_ obj: Notification) {
        placeField()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endTyping(keep: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            // Return finishes; with Option or Shift it starts a new line.
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.option) || flags.contains(.shift) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            endTyping(keep: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endTyping(keep: false)
            return true
        }
        return false
    }

    /// For checks: what typing into the field does.
    func type(_ text: String) {
        typing?.field.stringValue = text
        placeField()
    }

    /// Finishes the words being typed: they become a mark, or the mark they were is changed. Empty words leave
    /// nothing.
    func endTyping(keep: Bool) {
        guard let typing, let editor else { return }
        self.typing = nil
        let words = typing.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        typing.field.delegate = nil
        typing.field.removeFromSuperview()
        var mark = typing.mark
        if keep, !words.isEmpty {
            mark.text = words
            if typing.isNew { editor.add(mark) } else { editor.update(mark) }
            editor.selected = mark.id
        } else if keep, words.isEmpty, !typing.isNew {
            editor.remove(mark.id)
        }
        editor.commit()
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        redraw()
        onChange()
    }
}
