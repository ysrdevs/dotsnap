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
            // Another capture is shown whole again.
            if editor?.shot.id != oldValue?.shot.id {
                chosenZoom = nil
                middle = nil
                hurried = false
            }
            waitIfPacked()
            prepareHalves()
            editor?.changed = { [weak self] in self?.editorChanged() }
            needsLayout = true
            redraw()
        }
    }
    /// Called when the tool, the chosen mark or the way back changes, so the tool bar can follow.
    var onChange: () -> Void = {}
    /// Called to copy the picture, by Command-C on the canvas.
    var onCopy: () -> Void = {}
    /// Called when the picture is shown larger or smaller.
    var onZoom: () -> Void = {}

    private let field = CALayer.plain()
    private let sheet = CALayer.plain()
    private var fieldKey = ""
    /// The untouched picture as it lies in the part of the view it is shown in, at the size on show. Made
    /// once for a size and a place: drawing a mark over it is then a plain copy, and moving the picture
    /// keeps what was in view and draws only what comes into it.
    private var ground: (image: CGImage, key: String, frame: CGRect, seen: CGRect)?

    private enum Drag {
        case draw(String)
        case move(String, from: CGPoint, original: Mark)
        case handle(String, x: Int, y: Int)
        case cropNew(from: CGPoint)
        case cropMove(from: CGPoint, original: CGRect)
        case cropEdge(left: Bool, right: Bool, top: Bool, bottom: Bool, original: CGRect)
        /// Moving around a picture that is shown larger than fits, from the last place of the pointer.
        case pan(last: CGPoint)
    }
    private var drag: Drag?
    /// How large the picture is shown when scrolling has chosen a size, in points of the view to a pixel of
    /// the picture. Nil shows all of it.
    private var chosenZoom: CGFloat?
    /// The point of the picture at the middle of the view, while it is shown larger than fits.
    private var middle: CGPoint?
    /// Space is held: a drag moves around the picture whatever the tool.
    private var hand = false { didSet { if hand != oldValue { window?.invalidateCursorRects(for: self) } } }
    private var reported = ""
    /// The untouched picture at a half, a quarter, an eighth of its size and so on, made once in the
    /// background: what a size in between is drawn from while it is changing.
    private var halves: [CGImage] = []
    private var halvesFor = ""
    /// While the size or the place changes the picture is drawn fast, and a moment after the last change once
    /// more at its best.
    private var hurried = false
    private var finish: DispatchWorkItem?
    private var typing: (field: NSTextField, mark: Mark, isNew: Bool)?
    /// The open capture as it was opened, for as long as its picture is still being unpacked.
    private var waitingFor: Shot?
    /// The capture's small copy, shown in the picture's place meanwhile. Nil shows the plain well.
    private var standIn: CGImage?
    /// Pictures being unpacked, and any that wait for their turn.
    private var unpacking: [(picture: CGImage, work: Operation)] = []
    /// Two at a time: one that was passed over runs to its end, and the next need not wait for it.
    static let unpacker: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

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

    /// How many points of the view a pixel of the picture takes when all of the shown part is in view. Never
    /// more than it took on the screen it came from: left alone, a capture is not shown larger than life.
    var fit: CGFloat {
        guard let editor, shown.width > 0, shown.height > 0 else { return 1 }
        let room = CGSize(width: max(bounds.width - Self.margin * 2, 10), height: max(bounds.height - Self.margin * 2, 10))
        return min(room.width / shown.width, room.height / shown.height, 1 / editor.scale)
    }

    /// The largest a pixel is shown: eight times what it took on the screen it came from.
    var most: CGFloat { max(Self.largest / (editor?.scale ?? 1), fit) }
    static let largest: CGFloat = 8

    /// How many points of the view a pixel of the picture takes now: the fit, or what scrolling chose.
    var zoom: CGFloat {
        let fit = fit
        guard let chosenZoom, editor != nil else { return fit }
        return min(max(chosenZoom, fit), most)
    }

    /// Whether the picture is shown larger than fits it whole.
    var isZoomed: Bool { zoom > fit * 1.001 }

    /// The size on show, in per cent of the size on the screen the capture came from.
    var percent: Int { Int((zoom * (editor?.scale ?? 1) * 100).rounded()) }

    /// Where the shown part lies in the view. What fits is in the middle. What does not can be moved, until
    /// an edge of the picture is the margin away from the edge of the view.
    var sheetFrame: CGRect {
        let zoom = zoom, shown = shown
        let size = CGSize(width: (shown.width * zoom).rounded(), height: (shown.height * zoom).rounded())
        let at = isZoomed ? (middle ?? CGPoint(x: shown.midX, y: shown.midY)) : CGPoint(x: shown.midX, y: shown.midY)
        func place(_ extent: CGFloat, _ length: CGFloat, _ offset: CGFloat) -> CGFloat {
            guard length > extent - Self.margin * 2 else { return ((extent - length) / 2).rounded() }
            return min(max((extent / 2 - offset).rounded(), extent - Self.margin - length), Self.margin)
        }
        return CGRect(x: place(bounds.width, size.width, (at.x - shown.minX) * zoom), y: place(bounds.height, size.height, (at.y - shown.minY) * zoom), width: size.width, height: size.height)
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

    // MARK: Looking closer

    /// Shows the picture at another size. The point of it under `anchor`, a point of the view, stays where it
    /// is: the middle of the view when none is given.
    func setZoom(_ wanted: CGFloat, around anchor: CGPoint? = nil) {
        guard editor != nil, bounds.width > 0 else { return }
        // A mark being drawn or moved is not pulled from under the pointer.
        if case .pan? = drag {} else if drag != nil { return }
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let held = toPicture(anchor)
        let fit = fit
        let was = (zoom: zoom, frame: sheetFrame)
        let next = min(max(wanted, fit), most)
        if next <= fit * 1.001 {
            chosenZoom = nil
            middle = nil
        } else {
            chosenZoom = next
            // Where the middle of the view has to look for the held point to stay under the anchor.
            middle = CGPoint(x: held.x + (bounds.midX - anchor.x) / next, y: held.y + (bounds.midY - anchor.y) / next)
            settle()
        }
        // Scrolling on at either end changes nothing, and draws nothing.
        guard zoom != was.zoom || sheetFrame != was.frame else { return }
        zoomChanged()
    }

    /// One step larger or smaller, about the middle of the view.
    func zoomIn() { setZoom(zoom * 1.5) }
    func zoomOut() { setZoom(zoom / 1.5) }
    /// All of the picture again.
    func showAll() { setZoom(fit) }
    /// A pixel of the picture on a pixel of the screen it came from.
    func showLifeSize(around anchor: CGPoint? = nil) { setZoom(1 / (editor?.scale ?? 1), around: anchor) }

    /// Moves the picture by so many points of the view, as far as its edges allow.
    func pan(by delta: CGSize) {
        guard isZoomed else { return }
        let zoom = zoom, shown = shown
        let at = middle ?? CGPoint(x: shown.midX, y: shown.midY)
        let was = sheetFrame
        middle = CGPoint(x: at.x - delta.width / zoom, y: at.y - delta.height / zoom)
        settle()
        guard sheetFrame != was else { return }
        placeField()
        // Moving changes no size: the picture stays at its best, and what was in view is kept.
        if hurried { finishDrawing() } else { redraw() }
    }

    /// For checks: where the drawn picture lies in the view, and how many pixels were drawn for it.
    var drawn: (frame: CGRect, pixels: CGSize) {
        let image = sheet.contents.map { $0 as! CGImage }
        return (sheet.isHidden ? .zero : sheet.frame, CGSize(width: image?.width ?? 0, height: image?.height ?? 0))
    }

    /// For checks: the picture as it was last drawn, and a way to have it drawn from nothing.
    var drawnImage: CGImage? { sheet.contents.map { $0 as! CGImage } }
    func forgetGround() { ground = nil }

    /// Keeps the middle where the edges let it be, so that moving back starts at once.
    private func settle() {
        let frame = sheetFrame, zoom = zoom, shown = shown
        middle = CGPoint(x: (bounds.midX - frame.minX) / zoom + shown.minX, y: (bounds.midY - frame.minY) / zoom + shown.minY)
    }

    private func zoomChanged() {
        if let typing {
            let font = typingFont(typing.mark)
            typing.field.font = font
            typing.field.placeholderAttributedString = NSAttributedString(string: "Text", attributes: [.font: font, .foregroundColor: typing.mark.ink.rgb.ns(0.45)])
        }
        placeField()
        hurry()
        redraw()
        report()
    }

    /// Draws fast from now on, until nothing has changed for a moment.
    private func hurry() {
        hurried = true
        finish?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishDrawing() }
        finish = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Draws the picture at its best, if the last drawing was a fast one.
    func finishDrawing() {
        finish?.cancel()
        finish = nil
        guard hurried else { return }
        hurried = false
        redraw()
    }

    var isHurried: Bool { hurried }
    /// For checks: how many smaller copies of the picture are ready.
    var halvesReady: Int { halves.count }

    private func prepareHalves() {
        guard let editor, waitingFor == nil else {
            halves = []
            halvesFor = ""
            return
        }
        let id = editor.shot.id
        guard halvesFor != id else { return }
        halvesFor = id
        halves = []
        let picture = editor.picture
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var made: [CGImage] = []
            var last = picture
            while (last.width > 256 || last.height > 256), made.count < 6 {
                let size = CGSize(width: max(last.width / 2, 1), height: max(last.height / 2, 1))
                let source = last
                guard let next = Dots.bitmap(size: size, scale: 1, { context in
                    context.interpolationQuality = .high
                    Render.put(source, in: CGRect(origin: .zero, size: size), context)
                }) else { break }
                made.append(next)
                last = next
            }
            let ready = made
            DispatchQueue.main.async { [weak self] in
                guard let self, self.halvesFor == id else { return }
                self.halves = ready
            }
        }
    }

    /// Tells whoever shows the size, when it is another than was last told.
    private func report() {
        let now = "\(isZoomed)|\(percent)"
        guard now != reported else { return }
        reported = now
        onZoom()
    }

    /// What scrolling does: the way that takes a page back towards its top shows the picture larger, the
    /// other way smaller, about the point under the pointer, as a pinned picture does. A wheel says how many
    /// notches it turned, a trackpad how many points the fingers went.
    func scroll(by amount: CGFloat, precise: Bool, at point: CGPoint) {
        guard amount != 0 else { return }
        let factor = precise ? exp(min(max(amount, -200), 200) * 0.01) : pow(1.15, min(max(amount, -6), 6))
        setZoom(zoom * factor, around: point)
    }

    override func scrollWheel(with event: NSEvent) {
        guard editor != nil else {
            super.scrollWheel(with: event)
            return
        }
        // Once the fingers have left the trackpad nothing more changes: a size is chosen, not thrown.
        guard event.momentumPhase.isEmpty else { return }
        if event.modifierFlags.contains(.option) {
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            pan(by: CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
            return
        }
        scroll(by: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas, at: convert(event.locationInWindow, from: nil))
    }

    /// Two fingers spread or pinched on a trackpad.
    override func magnify(with event: NSEvent) {
        guard editor != nil else { return }
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    /// Two fingers tapped twice: closer to where they tapped, or back to the whole picture.
    override func smartMagnify(with event: NSEvent) {
        guard let editor else { return }
        if isZoomed {
            showAll()
        } else {
            let life = 1 / editor.scale
            setZoom(fit < life * 0.999 ? life : life * 2, around: convert(event.locationInWindow, from: nil))
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if hand, isZoomed { addCursorRect(bounds, cursor: .openHand) }
    }

    override func resignFirstResponder() -> Bool {
        hand = false
        return super.resignFirstResponder()
    }

    // MARK: Waiting for the picture

    /// Where the picture lies while it is drawn: all that laying it into a bitmap needs to know.
    private struct Place: Sendable {
        let id: String
        let full: CGRect, shown: CGRect, frame: CGRect, seen: CGRect
        let zoom: CGFloat, scale: CGFloat

        /// Pixels of the screen to a pixel of the picture.
        var ratio: CGFloat { zoom * scale }
        /// Each pixel of the picture as a square of whole pixels of the screen, where it is shown that large:
        /// looked at closely, a capture shows its pixels and not a blur of them.
        var crisp: Bool { ratio >= 3 || (ratio >= 1.99 && abs(ratio - ratio.rounded()) < 0.01) }
        /// The same for as long as a bitmap of the picture can be used again, moved or not.
        var key: String { "\(id)|\(zoom)|\(scale)|\(shown)|\(frame.size)" }

        /// Lays the untouched picture into a bitmap of the part on show.
        func lay(_ picture: CGImage, _ quality: CGInterpolationQuality, in context: CGContext) {
            context.saveGState()
            context.translateBy(x: frame.minX - seen.minX, y: frame.minY - seen.minY)
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -shown.minX, y: -shown.minY)
            context.interpolationQuality = quality
            Render.put(picture, in: full, context)
            context.restoreGState()
        }
    }

    /// Whether the picture is still being unpacked and the small copy, or the plain well, is shown for it.
    /// Everything else about the capture is there from the start: the tools, the marks and the way back are the
    /// editor's, and what is copied or saved meanwhile is drawn from the picture itself.
    var isWaiting: Bool { waitingFor != nil }
    /// For checks: how many pictures are being unpacked or wait for it, and how many were in this run.
    var unpackingNow: Int { unpacking.count }
    private(set) var unpackedSoFar = 0

    private func waitIfPacked() {
        // What was passed over and has not begun is not begun any more.
        unpacking.removeAll { passed in
            guard passed.picture !== editor?.picture, !passed.work.isExecuting else { return false }
            passed.work.cancel()
            return true
        }
        waitingFor = nil
        standIn = nil
        guard let editor, Library.shared.isPacked(editor.shot.id, editor.picture) else { return }
        waitingFor = editor.shot
        standIn = Library.shared.smallCopyAtHand(editor.shot.id)
    }

    /// Whether what the small copy shows is still what there is to see.
    private var standsIn: Bool {
        guard let editor, let waitingFor else { return false }
        return editor.shot == waitingFor && shown == waitingFor.frame && typing?.isNew != false
    }

    /// The small copy in exactly the place of the picture, made larger by the window server.
    private func showStandIn(_ place: Place) {
        withoutAnimation {
            sheet.isHidden = standIn == nil
            sheet.frame = place.frame
            sheet.borderWidth = place.seen == place.frame ? 1 : 0
            sheet.contents = standIn
        }
    }

    /// Unpacks the open capture's picture off the main thread, by drawing it there as it will be shown. macOS
    /// keeps what it has unpacked with the picture and lets go of it when memory is short, so the picture that
    /// is worked on, copied and saved is the very same one as ever.
    private func unpack(_ editor: Editor, _ place: Place) {
        let picture = editor.picture, shot = editor.shot
        guard !unpacking.contains(where: { $0.picture === picture }) else { return }
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, unowned work] in
            autoreleasepool {
                let ground = Dots.bitmap(size: place.seen.size, scale: place.scale) { place.lay(picture, place.crisp ? .none : .high, in: $0) }
                let veil = Veil(picture)
                veil.prepare(for: shot)
                let done = ObjectIdentifier(work)
                DispatchQueue.main.async { self?.unpacked(done, picture, ground: ground, veil: veil, place) }
            }
        }
        unpacking.append((picture, work))
        Self.unpacker.addOperation(work)
    }

    private func unpacked(_ work: ObjectIdentifier, _ picture: CGImage, ground made: CGImage?, veil: Veil, _ place: Place) {
        unpacking.removeAll { ObjectIdentifier($0.work) == work }
        unpackedSoFar += 1
        Library.shared.setUnpacked(place.id, picture)
        // The last capture chosen is the one shown: any other only stays unpacked for when it is.
        guard waitingFor != nil, let editor, editor.picture === picture else { return }
        editor.veil.adopt(veil)
        ground = made.map { ($0, place.key, place.frame, place.seen) }
        stopWaiting()
        redraw()
    }

    /// From here on the picture itself is drawn. If it is still being unpacked, drawing it waits for that.
    private func stopWaiting() {
        waitingFor = nil
        standIn = nil
        if let editor { Library.shared.setUnpacked(editor.shot.id, editor.picture) }
        prepareHalves()
    }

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
        // A window being dragged larger or smaller is a size changing too.
        if inLiveResize, editor != nil { hurry() }
        redraw()
        report()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        finishDrawing()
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
        // Shown larger than the view, only the part in view is drawn.
        let seen = frame.intersection(bounds)
        guard !seen.isNull, seen.width >= 1, seen.height >= 1 else {
            withoutAnimation { sheet.isHidden = true }
            return
        }
        let place = Place(id: editor.shot.id, full: editor.shot.full, shown: shown, frame: frame, seen: seen, zoom: zoom, scale: scale)
        if waitingFor != nil {
            if standsIn {
                showStandIn(place)
                unpack(editor, place)
                return
            }
            // Something was drawn or cropped already, and that is shown on the picture itself.
            stopWaiting()
        }
        let ratio = place.ratio, crisp = place.crisp
        // While the size is changing the picture is drawn in a hurry: from the smaller copy nearest above
        // the size on show, and where the screen has pixels to spare at half as many each way. Nothing of
        // that is kept.
        var source = editor.picture
        var drawScale = scale
        if hurried {
            let level = ratio < 1 ? Int((-log2(ratio)).rounded(.down)) : 0
            if level >= 1, !halves.isEmpty { source = halves[min(level, halves.count) - 1] }
            if !crisp, scale >= 2 { drawScale = scale / 2 }
        } else {
            // At rest: the picture at its best, made once for this size and place.
            let key = place.key
            if ground?.key != key || ground?.frame != frame || ground?.seen != seen {
                let old = ground?.key == key ? ground : nil
                let made = Dots.bitmap(size: seen.size, scale: scale) { context in
                    let all = CGRect(origin: .zero, size: seen.size)
                    guard let old else {
                        place.lay(editor.picture, crisp ? .none : .high, in: context)
                        return
                    }
                    // The same size, moved: what was in view is kept, and only the strips that came into
                    // view are drawn, one by one, so that no more of the picture is worked out than they hold.
                    let kept = old.seen.offsetBy(dx: frame.minX - old.frame.minX - seen.minX, dy: frame.minY - old.frame.minY - seen.minY).intersection(all)
                    var strips = [all]
                    if !kept.isNull, kept.width >= 1, kept.height >= 1 {
                        context.saveGState()
                        context.clip(to: kept)
                        context.interpolationQuality = .none
                        Render.put(old.image, in: old.seen.offsetBy(dx: frame.minX - old.frame.minX - seen.minX, dy: frame.minY - old.frame.minY - seen.minY), context)
                        context.restoreGState()
                        strips = [
                            CGRect(x: all.minX, y: all.minY, width: all.width, height: kept.minY - all.minY),
                            CGRect(x: all.minX, y: kept.maxY, width: all.width, height: all.maxY - kept.maxY),
                            CGRect(x: all.minX, y: kept.minY, width: kept.minX - all.minX, height: kept.height),
                            CGRect(x: kept.maxX, y: kept.minY, width: all.maxX - kept.maxX, height: kept.height),
                        ]
                    }
                    for strip in strips where strip.width > 0 && strip.height > 0 {
                        context.saveGState()
                        context.clip(to: strip)
                        place.lay(editor.picture, crisp ? .none : .high, in: context)
                        context.restoreGState()
                    }
                }
                ground = made.map { ($0, key, frame, seen) }
            }
        }
        var shot = editor.shot
        // Words being typed are shown by the text field, not by the mark under it.
        if let typing { shot.marks.removeAll { $0.id == typing.mark.id } }
        let cropping = editor.tool == .crop
        if cropping { shot.crop = nil }
        let accent = Look.accent
        let still = hurried ? nil : ground?.image
        let image = Dots.bitmap(size: seen.size, scale: drawScale) { context in
            // The dots of the well show through a capture's clear parts, such as round window corners.
            if let still {
                context.interpolationQuality = .none
                Render.put(still, in: CGRect(origin: .zero, size: seen.size), context)
            } else {
                place.lay(source, crisp ? .none : .low, in: context)
            }
            context.translateBy(x: frame.minX - seen.minX, y: frame.minY - seen.minY)
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -shown.minX, y: -shown.minY)
            Render.marks(shot, veil: editor.veil, in: context)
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
            sheet.frame = seen
            // The line round the picture is its edge: with an edge out of view there is none to draw.
            sheet.borderWidth = seen == frame ? 1 : 0
            sheet.contentsScale = drawScale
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
        if hand, isZoomed {
            drag = .pan(last: viewPoint)
            return
        }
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
                // With nothing under the pointer, a drag moves around a picture shown larger than fits.
                if isZoomed { drag = .pan(last: viewPoint) }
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
        case .pan(let last):
            pan(by: CGSize(width: viewPoint.x - last.x, height: viewPoint.y - last.y))
            self.drag = .pan(last: viewPoint)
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
        case .pan:
            return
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

    /// The middle button of a mouse moves around the picture too.
    override func otherMouseDown(with event: NSEvent) {
        guard isZoomed, drag == nil else { return }
        drag = .pan(last: convert(event.locationInWindow, from: nil))
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard case .pan? = drag else { return }
        drag(to: convert(event.locationInWindow, from: nil))
    }

    override func otherMouseUp(with event: NSEvent) {
        guard case .pan? = drag else { return }
        release()
    }

    // MARK: The keyboard

    /// Does what a key does. Returns false for a key the canvas has no use for.
    @discardableResult
    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard let editor else { return false }
        let plain = modifiers.intersection([.command, .control, .option]).isEmpty
        if modifiers.intersection([.command, .control, .option]) == .command {
            switch characters {
            case "=", "+": zoomIn(); return true
            case "-": zoomOut(); return true
            case "9": showAll(); return true
            default: break
            }
        }
        switch code {
        case 49:
            // Space, held: the hand that moves around the picture.
            guard plain else { return false }
            hand = true
            return true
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

    /// A key was let go. Only Space matters: the hand is put down.
    func keyReleased(code: UInt16) {
        if code == 49 { hand = false }
    }

    override func keyUp(with event: NSEvent) {
        keyReleased(code: event.keyCode)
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
        guard editor != nil else { return }
        let input = NSTextField(string: mark.text)
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.font = typingFont(mark)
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

    /// The words being typed, as large as they will be drawn at the size on show.
    private func typingFont(_ mark: Mark) -> NSFont {
        .systemFont(ofSize: Render.pick(Render.textSizes, mark.weight) * (editor?.scale ?? 1) * zoom, weight: .bold)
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
