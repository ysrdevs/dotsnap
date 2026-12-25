import AppKit

/// Gives back memory while nobody looks. A capture is held as macOS handed it over, a whole screen of plain
/// pixels, so that everything done with it is quick. A while after the window was closed, the same picture read
/// back from its file takes its place, which weighs next to nothing until it is drawn.
///
/// The window keeps what it had on show, and the work on the open capture is not touched: opened again it is
/// there at once, as it was. The picture behind it is unpacked in the background meanwhile.
@MainActor
enum Rest {
    /// How long nothing has to happen first, in seconds. Longer than the capture in the corner stays, whose
    /// buttons need the picture, so that a second look within moments finds everything still there.
    static var patience: TimeInterval = 10
    private static var due: DispatchWorkItem?

    /// Asked for when a capture's file was written and when the window closes. Only the last time counts.
    static func soon() {
        due?.cancel()
        due = nil
        guard patience.isFinite else { return }
        let work = DispatchWorkItem { now() }
        due = work
        DispatchQueue.main.asyncAfter(deadline: .now() + patience, execute: work)
    }

    /// Whether nobody has the window open. One in the Dock, or hidden with the app, comes back without being
    /// asked for, and counts as open.
    static var isAway: Bool {
        guard let window = MainWindow.made?.window else { return true }
        return !window.isVisible && !window.isMiniaturized && !NSApp.isHidden
    }

    static func now() {
        due?.cancel()
        due = nil
        // Closing the window asks again. The other two are over in a moment.
        guard isAway else { return }
        guard !CardController.shared.isShowing, !Capturer.busy else { return soon() }
        MainWindow.made?.rest()
        // A window that was never made has nothing drawn to open with: it needs the picture it will show.
        Library.shared.letGo(but: MainWindow.made == nil ? Library.shared.selected : nil) { id, picture in
            MainWindow.made?.root.editor.canvas.take(picture, for: id)
        }
    }

    /// The window is about to open: what was let go is unpacked in the background, what it shows first of all.
    static func over() {
        due?.cancel()
        due = nil
        let canvas = MainWindow.made?.root.editor.canvas
        canvas?.wake()
        Library.shared.unpack(but: canvas?.editor?.shot.id)
    }
}
