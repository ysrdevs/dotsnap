import AppKit

/// Takes a capture from start to finish: asks the screen for its picture, lets the user choose the part, and
/// hands the result to the history, the clipboard, the folder and the corner of the screen.
@MainActor
enum Capturer {
    /// A capture is being chosen or taken.
    private(set) static var busy = false
    /// What went wrong the last time, in words, or nil.
    private(set) static var lastError: String?
    /// Called when macOS has not allowed captures, so the app can say where the switch is.
    static var needsPermission: () -> Void = {}
    /// Called with every new capture.
    static var taken: (Shot, ScreenInfo) -> Void = { _, _ in }

    /// Starts a capture and does not wait for it. `delay` gives a menu time to close first.
    static func start(_ mode: CaptureMode, delay: TimeInterval = 0) {
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await run(mode)
        }
    }

    /// Takes one capture. Returns it, or nil when it was given up or could not be taken.
    @discardableResult
    static func run(_ mode: CaptureMode) async -> Shot? {
        // The shortcut again while choosing gives the capture up, like pressing Escape.
        if busy {
            OverlayController.shared.cancel()
            return nil
        }
        guard Permission.state == .granted else {
            needsPermission()
            return nil
        }
        busy = true
        lastError = nil
        defer { busy = false }
        do {
            let source = Screens.source
            let screens = source.screens()
            guard !screens.isEmpty else { throw CaptureError.noScreen }
            switch mode {
            case .screen:
                guard let screen = Screens.screen(at: source.pointer(), among: screens) else { throw CaptureError.noScreen }
                let picture = try await look { try await source.grab(screen) }
                return finish(picture, mode: .screen, source: screen.name, scale: screen.scale, on: screen)
            case .area, .window:
                // The screens are taken first and shown still, so what is chosen is what was there when the
                // shortcut was pressed: an open menu stays open in the picture.
                let (frozen, windows) = try await look {
                    var frozen: [(ScreenInfo, CGImage)] = []
                    for screen in screens { frozen.append((screen, try await source.grab(screen))) }
                    return (frozen, source.windows())
                }
                guard let pick = await OverlayController.shared.pick(mode: mode, screens: frozen, windows: windows) else { return nil }
                switch pick {
                case .area(let screen, let rect):
                    guard let whole = frozen.first(where: { $0.0.id == screen.id })?.1, let part = Trim.crop(whole, to: rect, scale: screen.scale) else { return nil }
                    return finish(part, mode: .area, source: screen.name, scale: screen.scale, on: screen)
                case .window(let window):
                    let screen = Screens.screen(at: CGPoint(x: window.frame.midX, y: window.frame.midY), among: screens) ?? screens[0]
                    var picture = try await source.grab(window)
                    // What macOS hands over decides the scale: a window is as many pixels as it is.
                    let scale = window.frame.width > 0 ? max((CGFloat(picture.width) / window.frame.width).rounded(), 1) : screen.scale
                    if Preferences.shared.windowShadow, let shadowed = Trim.shadowed(picture, scale: scale) { picture = shadowed }
                    return finish(picture, mode: .window, source: window.app, scale: scale, on: screen)
                }
            }
        } catch {
            lastError = error.localizedDescription
            if case CaptureError.notAllowed = error {
                needsPermission()
            } else {
                report(error.localizedDescription)
            }
            return nil
        }
    }

    /// The screen is being pictured for a capture.
    private static var looking = false
    /// The corner of the last capture, when it was ready while the screen was being pictured.
    private static var corner: (() -> Void)?

    /// Pictures the screen for a capture, and only then waits until the last one is everywhere it goes. So the
    /// picture is of the moment the shortcut was pressed, and everything after it is still one at a time.
    private static func look<T>(_ picture: () async throws -> T) async throws -> T {
        looking = true
        defer {
            looking = false
            corner?()
            corner = nil
            Library.shared.settleNew()
        }
        return try await picture()
    }

    /// Shows a capture in the corner. A window that opens while the screen is being pictured could turn up in the
    /// picture, for macOS leaves out only what it knew of when it began, so the corner waits for that.
    private static func show(_ shot: Shot, on screen: ScreenInfo) {
        if looking { corner = { taken(shot, screen) } } else { taken(shot, screen) }
    }

    private static func finish(_ picture: CGImage, mode: CaptureMode, source: String, scale: CGFloat, on screen: ScreenInfo) -> Shot {
        let preferences = Preferences.shared, library = Library.shared
        let claim = preferences.copiesAfterCapture ? Clipboard.claim() : nil
        let format = preferences.savesAfterCapture ? preferences.format : nil, folder = preferences.saveFolder
        let shot = Shot(mode: mode, source: source, width: picture.width, height: picture.height, scale: Double(scale))
        // The small copy for the corner is made while the picture is packed.
        nonisolated(unsafe) var thumb: CGImage?
        let shrinking = DispatchWorkItem { autoreleasepool { thumb = Render.thumb(shot, picture: picture) } }
        DispatchQueue.global(qos: .userInitiated).async(execute: shrinking)
        // The rest is done in the background in this order: the clipboard, the corner, the history, the folder.
        // So whoever sees the capture in the corner can paste it, and neither waits for a disk.
        library.add(shot, picture) { png in
            if let png, let claim {
                let tiff = PictureFile.tiff(picture, scale: Double(scale))
                Handback.leave { Clipboard.fill(claim, png: png, tiff: tiff) }
            }
            shrinking.wait()
            let small = thumb
            Handback.leave {
                if let small { library.keep(newThumb: small, for: shot.id) }
                show(shot, on: screen)
            }
        }
        library.underway = shot.id
        library.inBackground {
            if let format {
                Exporter.save(shot, picture, as: format, to: folder) { result in
                    if case .failure(let failure) = result { lastError = failure.localizedDescription }
                }
            }
            Handback.leave { library.underway = nil }
        }
        return shot
    }

    /// Waits until every capture taken so far is on the clipboard, in the history and in the folder, each as
    /// far as it is meant to be. For checks, and before the app quits.
    static func settle() {
        Library.shared.settle()
        if Library.shared.writeAgain() { Library.shared.settle() }
    }

    /// Says what went wrong. A scratch home shows nothing: the words are kept for the checks.
    private static func report(_ words: String) {
        guard App.scratchHome == nil else { return }
        let alert = NSAlert()
        alert.messageText = "The capture was not taken"
        alert.informativeText = words
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
