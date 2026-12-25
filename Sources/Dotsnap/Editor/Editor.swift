import AppKit

/// What the pointer does on a capture.
enum Tool: String, CaseIterable {
    case select, arrow, line, box, text, highlight, hide, step, crop

    var title: String {
        switch self {
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .box: return "Box"
        case .text: return "Text"
        case .highlight: return "Highlight"
        case .hide: return "Hide"
        case .step: return "Step"
        case .crop: return "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .box: return "rectangle"
        case .text: return "textformat"
        case .highlight: return "highlighter"
        case .hide: return "square.grid.3x3.fill"
        case .step: return "1.circle"
        case .crop: return "crop"
        }
    }

    /// The key that chooses it.
    var key: Character {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .box: return "b"
        case .text: return "t"
        case .highlight: return "h"
        case .hide: return "x"
        case .step: return "n"
        case .crop: return "c"
        }
    }

    /// What the line under the picture says while it is chosen.
    var hint: String {
        switch self {
        case .select: return "Click a mark to choose it. Drag it to move it, press Delete to take it off."
        case .arrow: return "Drag from where the arrow starts to what it points at. Shift keeps it straight."
        case .line: return "Drag to draw a line. Shift keeps it straight."
        case .box: return "Drag a box around something. Shift makes it square."
        case .text: return "Click where the words go and type. Return finishes."
        case .highlight: return "Drag over what should stand out, like a marker pen."
        case .hide: return "Drag over what nobody should read."
        case .step: return "Click to number the steps: 1, 2, 3."
        case .crop: return "Drag the corners to what you want to keep, then press Return."
        }
    }

    var kind: Mark.Kind? {
        switch self {
        case .arrow: return .arrow
        case .line: return .line
        case .box: return .box
        case .text: return .text
        case .highlight: return .highlight
        case .hide: return .hide
        case .step: return .step
        case .select, .crop: return nil
        }
    }

    /// Whether the colour matters to it. A hidden part has none.
    var usesInk: Bool { self != .hide && self != .crop && self != .select }
}

/// One capture being worked on: its marks, what is chosen, and the way back.
@MainActor
final class Editor {
    private(set) var shot: Shot
    private(set) var picture: CGImage
    let veil: Veil

    /// A capture opens on Select: a click on it moves or chooses, and draws nothing by accident.
    var tool: Tool = .select {
        didSet {
            guard tool != oldValue else { return }
            if tool != .select, let chosen = chosenMark, chosen.kind != tool.kind { selected = nil }
            cropDraft = tool == .crop ? shot.frame : nil
            changed()
        }
    }
    /// The colour, weight and way of hiding new marks get. Changing one also changes the chosen mark.
    var ink: Ink { didSet { if ink != oldValue { Preferences.shared.ink = ink; restyle { $0.ink = ink } } } }
    var weight: Int { didSet { if weight != oldValue { Preferences.shared.weight = weight; restyle { $0.weight = weight } } } }
    var hideStyle: Mark.HideStyle { didSet { if hideStyle != oldValue { Preferences.shared.hideStyle = hideStyle; restyle { if $0.kind == .hide { $0.style = hideStyle } } } } }
    /// The chosen mark.
    var selected: String? { didSet { if selected != oldValue { adoptStyle(); changed() } } }
    /// The rectangle being tried out while the crop tool is chosen, in the picture's pixels.
    var cropDraft: CGRect?
    /// Called whenever there is something new to draw.
    var changed: () -> Void = {}

    private struct State: Equatable {
        var marks: [Mark]
        var crop: CGRect?
    }
    private var past: [State] = []
    private var future: [State] = []

    init(shot: Shot, picture: CGImage, veil: Veil) {
        self.shot = shot
        self.picture = picture
        self.veil = veil
        ink = Preferences.shared.ink
        weight = Preferences.shared.weight
        hideStyle = Preferences.shared.hideStyle
        past = [State(marks: shot.marks, crop: shot.crop)]
    }

    /// Takes the same picture from another place. Nothing else about the work on it changes. The veil is the
    /// library's own, which hears of it there.
    func take(_ picture: CGImage) { self.picture = picture }

    var scale: CGFloat { CGFloat(shot.scale) }
    var chosenMark: Mark? { shot.marks.first { $0.id == selected } }
    var canUndo: Bool { past.count > 1 }
    var canRedo: Bool { !future.isEmpty }

    /// A mark of the kind the tool draws, at a point, with the settings in use.
    func newMark(_ kind: Mark.Kind, at point: CGPoint) -> Mark {
        var mark = Mark(kind: kind, a: point, b: point, ink: ink, weight: weight)
        mark.style = hideStyle
        if kind == .step { mark.number = shot.nextStep }
        return mark
    }

    func add(_ mark: Mark) {
        shot.marks.append(mark)
        changed()
    }

    /// Changes a mark in place. Nothing is kept until `commit`.
    func update(_ mark: Mark) {
        guard let at = shot.marks.firstIndex(where: { $0.id == mark.id }) else { return }
        shot.marks[at] = mark
        changed()
    }

    func remove(_ id: String) {
        shot.marks.removeAll { $0.id == id }
        if selected == id { selected = nil }
        changed()
    }

    private func restyle(_ change: (inout Mark) -> Void) {
        guard var mark = chosenMark else { changed(); return }
        let before = mark
        change(&mark)
        guard mark != before else { changed(); return }
        update(mark)
        commit()
    }

    /// Choosing a mark shows its colour and weight in the tool bar, and the next mark is drawn the same way.
    private func adoptStyle() {
        guard let mark = chosenMark else { return }
        if mark.kind != .hide { ink = mark.ink }
        weight = mark.weight
        if mark.kind == .hide { hideStyle = mark.style }
    }

    /// The mark on top at a point: drawn marks first, then marker pen, then hidden parts, as they are drawn.
    func mark(at point: CGPoint, slack: CGFloat) -> Mark? {
        let drawn = shot.marks.filter { $0.kind != .hide && $0.kind != .highlight }
        let pens = shot.marks.filter { $0.kind == .highlight }
        let hidden = shot.marks.filter { $0.kind == .hide }
        for group in [drawn, pens, hidden] {
            if let found = group.last(where: { Render.hit($0, at: point, scale: scale, slack: slack) }) { return found }
        }
        return nil
    }

    /// Keeps what was just done: it can be undone from here, and the history has it.
    func commit() {
        let now = State(marks: shot.marks, crop: shot.crop)
        guard now != past.last else { return }
        past.append(now)
        future = []
        Library.shared.update(shot)
        changed()
    }

    func undo() {
        guard past.count > 1 else { return }
        future.append(past.removeLast())
        restore(past[past.count - 1])
    }

    func redo() {
        guard let next = future.popLast() else { return }
        past.append(next)
        restore(next)
    }

    private func restore(_ state: State) {
        shot.marks = state.marks
        shot.crop = state.crop
        if let selected, !shot.marks.contains(where: { $0.id == selected }) { self.selected = nil }
        if tool == .crop { cropDraft = shot.frame }
        Library.shared.update(shot)
        changed()
    }

    /// Keeps only the tried-out rectangle. One that covers everything means no cropping at all.
    func applyCrop() {
        guard let draft = cropDraft else { return }
        let kept = draft.integral.intersection(shot.full)
        guard kept.width >= 2, kept.height >= 2 else { return }
        shot.crop = kept == shot.full ? nil : kept
        tool = .select
        commit()
        changed()
    }

    func clearMarks() {
        guard !shot.marks.isEmpty else { return }
        shot.marks = []
        selected = nil
        commit()
    }

    /// The picture as it now stands, to copy, save or pin.
    func rendered() -> CGImage? {
        Render.image(shot, picture: picture, veil: veil)
    }
}
