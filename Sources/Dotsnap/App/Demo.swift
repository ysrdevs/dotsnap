import AppKit

/// A made-up Mac's worth of captures, for pictures and checks. Nothing of anybody's real screen is in it:
/// every picture comes from `MadeUpScreen`.
@MainActor
enum Demo {
    /// DOTSNAP_DEMO names the scene: editor, hide, text, crop, empty, settings, permission, welcome, about,
    /// area, window, desk.
    static let scene = App.environment["DOTSNAP_DEMO"] ?? "editor"
    /// DOTSNAP_STEP is how far along a scene is: how many marks are on the picture, or how far a drag has got
    /// from 0 to 1. The film is made of pictures that differ only in this.
    static let step: Double? = App.environment["DOTSNAP_STEP"].flatMap(Double.init)

    /// A place in the browser window's picture, in pixels, from a place in the window in points.
    static func browser(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (x + Trim.shadowSide) * 2, y: (y + Trim.shadowTop) * 2)
    }

    /// What is drawn on the browser's picture, in the order someone would draw it.
    static func browserMarks() -> [Mark] {
        let secrets = MadeUpScreen.secrets
        return [
            Mark(kind: .hide, a: browser(secrets.minX - 4, secrets.minY - 6), b: browser(secrets.maxX + 4, secrets.maxY - 14), weight: 2, style: .pixelate),
            Mark(kind: .box, a: browser(26, 318), b: browser(170, 368), ink: .orange, weight: 2),
            Mark(kind: .step, a: browser(12, 343), b: browser(12, 343), ink: .violet, weight: 2, number: 1),
            Mark(kind: .arrow, a: browser(424, 384), b: browser(294, 349), ink: .red, weight: 2),
            Mark(kind: .text, a: browser(432, 374), b: browser(432, 374), ink: .red, weight: 1, text: "Sign out after"),
            Mark(kind: .step, a: browser(300, 316), b: browser(300, 316), ink: .violet, weight: 2, number: 2),
            Mark(kind: .highlight, a: browser(30, 378), b: browser(262, 398), ink: .yellow),
        ]
    }

    /// What is drawn on the chart: two numbered steps and a marker pen over the total.
    static func chartMarks() -> [Mark] {
        func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x + Trim.shadowSide) * 2, y: (y + Trim.shadowTop) * 2) }
        return [
            Mark(kind: .highlight, a: place(500, 50), b: place(610, 74), ink: .yellow),
            Mark(kind: .arrow, a: place(470, 150), b: place(566, 176), ink: .blue, weight: 2),
            Mark(kind: .text, a: place(330, 132), b: place(330, 132), ink: .blue, weight: 1, text: "Best month yet"),
        ]
    }

    /// Fills the history as if a morning's work had been captured: a whole screen, two windows, an area, and
    /// last the browser's window with marks on it. `marks` is how many of those are on it; nil is all.
    /// The time on the made-up screen's clock, today: pictures taken a minute apart then say the same.
    nonisolated static var clock: Date { Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) ?? Date() }

    @discardableResult
    static func fill(marks: Int? = nil, now: Date = Demo.clock) -> Shot {
        let screen = MadeUpScreen()
        let library = Library.shared
        let whole = screen.whole()
        library.add(whole, mode: .screen, source: MadeUpScreen.screen.name, scale: 2, date: now.addingTimeInterval(-26 * 3600))
        if let notes = Trim.shadowed(screen.picture(of: MadeUpScreen.notes), scale: 2) {
            library.add(notes, mode: .window, source: MadeUpScreen.notes.app, scale: 2, date: now.addingTimeInterval(-3 * 3600))
        }
        if let area = Trim.crop(whole, to: CGRect(x: 96, y: 150, width: 420, height: 250), scale: 2) {
            library.add(area, mode: .area, source: MadeUpScreen.screen.name, scale: 2, date: now.addingTimeInterval(-52 * 60))
        }
        if let charts = Trim.shadowed(screen.picture(of: MadeUpScreen.charts), scale: 2) {
            var shot = library.add(charts, mode: .window, source: MadeUpScreen.charts.app, scale: 2, date: now.addingTimeInterval(-14 * 60))
            shot.marks = chartMarks()
            library.update(shot)
        }
        let browser = Trim.shadowed(screen.picture(of: MadeUpScreen.browser), scale: 2) ?? screen.picture(of: MadeUpScreen.browser)
        var shot = library.add(browser, mode: .window, source: MadeUpScreen.browser.app, scale: 2, date: now.addingTimeInterval(-60))
        let all = browserMarks()
        shot.marks = Array(all.prefix(marks ?? all.count))
        library.update(shot)
        library.selected = shot.id
        return shot
    }

    /// Sets the window up for the scene and returns the view to take the picture of.
    static func stage() -> NSView {
        let main = MainWindow.shared
        // Pretended in a scratch home, so the window can say which keys take a capture.
        Hotkeys.apply()
        switch scene {
        case "empty":
            main.show(.capture)
        case "settings":
            fill()
            main.show(.settings)
            // The made-up Mac saves to its Desktop, as a new Mac does.
            main.root.settings.folder.title = "Desktop"
        case "permission":
            Permission.override = .denied
            main.show(.permission)
        case "welcome":
            // A Mac that has not been asked anything yet, unless DOTSNAP_PERMISSION says it has allowed it.
            if App.environment["DOTSNAP_PERMISSION"] == nil { Permission.override = .denied }
            main.show(.welcome)
        case "about":
            let about = AboutWindowController.shared
            about.show()
            if let view = about.view { return view }
            main.show(.capture)
        case "area", "window":
            return overlay()
        case "desk":
            return desk()
        default:
            fill(marks: step.map { Int($0) })
            main.show(.capture)
            let pane = main.root.editor
            switch scene {
            case "hide":
                pane.editor?.tool = .hide
                pane.editor?.selected = pane.editor?.shot.marks.first { $0.kind == .hide }?.id
            case "text":
                pane.editor?.tool = .text
                pane.editor?.selected = pane.editor?.shot.marks.first { $0.kind == .text }?.id
            case "crop":
                pane.editor?.tool = .crop
                pane.editor?.cropDraft = CGRect(origin: browser(14, 96), size: CGSize(width: 592 * 2, height: 286 * 2))
                pane.canvas.redraw()
            case "select":
                pane.editor?.tool = .select
                pane.editor?.selected = pane.editor?.shot.marks.first { $0.kind == .arrow }?.id
            default:
                pane.editor?.selected = nil
            }
            // DOTSNAP_ZOOM=<per cent>: the picture looked at that closely, about DOTSNAP_AT=<x>,<y> of it.
            if let percent = App.environment["DOTSNAP_ZOOM"].flatMap(Double.init), let editor = pane.editor {
                main.root.layoutSubtreeIfNeeded()
                let canvas = pane.canvas
                let at = (App.environment["DOTSNAP_AT"] ?? "").split(separator: ",").compactMap { Double($0) }
                let point = at.count == 2 ? CGPoint(x: at[0], y: at[1]) : CGPoint(x: canvas.shown.midX, y: canvas.shown.midY)
                canvas.setZoom(CGFloat(percent) / 100 / editor.scale, around: nil)
                let now = canvas.toView(point)
                canvas.pan(by: CGSize(width: canvas.bounds.midX - now.x, height: canvas.bounds.midY - now.y))
                canvas.finishDrawing()
            }
            pane.refresh()
        }
        return main.root
    }

    /// The made-up screen while a capture is being chosen: an area half dragged, or a window pointed at.
    private static func overlay() -> NSView {
        let screen = MadeUpScreen()
        // For an area the chart is in front, so the drag goes round a whole window.
        if scene != "window" { screen.stack = [MadeUpScreen.charts, MadeUpScreen.browser, MadeUpScreen.notes] }
        let controller = OverlayController.shared
        controller.present(mode: scene == "window" ? .window : .area, screens: [(MadeUpScreen.screen, screen.whole())], windows: screen.windows())
        let view = controller.views[0]
        if scene == "window" {
            view.pointerMoved(to: CGPoint(x: 520, y: 640))
        } else {
            // The drag goes from above the chart's left to under its right.
            let from = CGPoint(x: 76, y: 74), to = CGPoint(x: 736, y: 524)
            let along = min(max(step ?? 1, 0), 1)
            if step == 0 {
                view.pointerMoved(to: from)
            } else {
                view.begin(at: from)
                view.drag(to: CGPoint(x: from.x + (to.x - from.x) * along, y: from.y + (to.y - from.y) * along))
            }
        }
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// The made-up screen with a capture pinned over it and the newest one shown in the corner, as one picture.
    private static func desk() -> NSView {
        let shot = fill()
        let screen = MadeUpScreen()
        screen.stack = [MadeUpScreen.notes]
        let size = MadeUpScreen.screen.frame.size
        let library = Library.shared
        let chart = library.shots.first { $0.source == MadeUpScreen.charts.app }
        let pin = chart.flatMap { PinController.shared.pin($0.id) }
        // The scene is put together in sRGB, whatever colours this Mac's screen has.
        pin?.window?.colorSpace = .sRGB
        pin?.show()
        pin?.setHovering(step == 1)
        CardController.shared.show(shot)
        let card = CardController.shared.view
        card?.setHovering(true)
        pin?.layoutSubtreeIfNeeded()
        card?.layoutSubtreeIfNeeded()
        let pinPicture = pin.flatMap { Capture.image(of: $0) }
        let cardPicture = card.flatMap { Capture.image(of: $0) }
        let view = PictureView(frame: CGRect(origin: .zero, size: size))
        view.picture = Dots.bitmap(size: size, scale: 2) { context in
            // Only the notes are open on this desk, with the pinned chart floating beside them.
            Render.put(screen.whole(), in: CGRect(origin: .zero, size: size), context)
            if let pin, let pinPicture {
                let zoom: CGFloat = 0.78
                let frame = CGRect(x: 96, y: 150, width: (pin.natural.width * zoom).rounded(), height: (pin.natural.height * zoom).rounded())
                if pin.seeThrough {
                    Render.put(pinPicture, in: frame, context)
                } else {
                    let shape = CGPath(roundedRect: frame, cornerWidth: 6, cornerHeight: 6, transform: nil)
                    context.saveGState()
                    context.setShadow(offset: CGSize(width: 0, height: -20), blur: 44, color: RGB.black.cg(0.6))
                    context.setFillColor(Look.well.cg())
                    context.addPath(shape)
                    context.fillPath()
                    context.restoreGState()
                    context.saveGState()
                    context.addPath(shape)
                    context.clip()
                    Render.put(pinPicture, in: frame, context)
                    context.restoreGState()
                }
            }
            if let card, let cardPicture {
                let frame = CGRect(x: size.width - card.bounds.width - 20, y: size.height - card.bounds.height - 20, width: card.bounds.width, height: card.bounds.height)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -16), blur: 36, color: RGB.black.cg(0.55))
                context.setFillColor(Look.cardTop.cg())
                context.addPath(CGPath(roundedRect: frame, cornerWidth: 14, cornerHeight: 14, transform: nil))
                context.fillPath()
                context.restoreGState()
                Render.put(cardPicture, in: frame, context)
            }
        }
        return view
    }
}

/// A view that shows one picture and nothing else.
final class PictureView: FlippedView {
    var picture: CGImage? {
        didSet {
            wantsLayer = true
            layer?.contents = picture
            layer?.contentsGravity = .resize
        }
    }
}
