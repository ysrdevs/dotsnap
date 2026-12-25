import AppKit
import ScreenCaptureKit

/// A screen as the app sees it. Places are in the system's own count: points from the top left of the main
/// screen, downwards.
struct ScreenInfo: Equatable {
    var id: UInt32
    var name: String
    var frame: CGRect
    var scale: CGFloat
}

/// A window on screen that can be captured.
struct WindowInfo: Equatable {
    var id: UInt32
    var app: String
    var title: String
    var frame: CGRect
}

enum CaptureError: LocalizedError {
    case notAllowed
    case noScreen
    case windowGone
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notAllowed: return "macOS has not allowed Dotsnap to capture the screen."
        case .noScreen: return "That screen is no longer there."
        case .windowGone: return "That window is no longer there."
        case .failed(let why): return "The capture did not work: \(why)"
        }
    }
}

/// Where pictures of the screen come from: the Mac, or a made-up one for pictures and checks.
@MainActor
protocol ScreenSource {
    func screens() -> [ScreenInfo]
    /// The windows on screen, the front one first.
    func windows() -> [WindowInfo]
    /// Where the pointer is.
    func pointer() -> CGPoint
    /// The whole of one screen, in its own pixels.
    func grab(_ screen: ScreenInfo) async throws -> CGImage
    /// One window by itself, in pixels, clear outside its rounded corners.
    func grab(_ window: WindowInfo) async throws -> CGImage
    /// A whole screen, as one of several pictures that share a list.
    func grab(_ screen: ScreenInfo, from list: ScreenList) async throws -> CGImage
}

extension ScreenSource {
    /// Where there is no list to share, every picture is one by itself.
    func grab(_ screen: ScreenInfo, from list: ScreenList) async throws -> CGImage { try await grab(screen) }
}

/// macOS's list of what is on the screen, for the length of one capture. macOS wants it for every picture and
/// takes a moment to make it, so the pictures of one capture share it.
///
/// A kept list serves a picture only while nothing that picture depends on has changed. Otherwise, or when
/// the picture cannot be taken from it, the list is asked for again, as it would be for a picture by itself.
@MainActor
final class ScreenList {
    struct Listed {
        /// What macOS handed over. A made-up screen has none.
        var content: SCShareableContent?
        /// The screens, and the app's own windows that must not be in a picture, just before the list was asked for.
        var screens: [ScreenInfo]
        var hidden: Set<UInt32>
        /// The screens in the list.
        var displays: Set<UInt32>

        /// Whether a picture of a screen can be taken from it. A window of the app's own that has opened since
        /// is not in the list, and so could not be left out.
        func serves(_ screen: ScreenInfo, screens now: [ScreenInfo], hidden own: Set<UInt32>) -> Bool {
            now == screens && displays.contains(screen.id) && own.isSubset(of: hidden)
        }
    }

    private var kept: Listed?

    func picture(ifServes serves: (Listed) -> Bool, ask: @MainActor () async throws -> Listed, take: @MainActor (Listed) async throws -> CGImage) async throws -> CGImage {
        if let kept, serves(kept), let picture = try? await take(kept) { return picture }
        let listed = try await ask()
        kept = listed
        return try await take(listed)
    }
}

@MainActor
enum Screens {
    /// A scratch home looks at a made-up screen and never at the real one, unless the run is the screen check.
    static var source: ScreenSource = (App.scratchHome != nil && !App.realScreen) ? MadeUpScreen() : LiveScreen()

    /// The screen a point is on, or the first one.
    static func screen(at point: CGPoint, among screens: [ScreenInfo]) -> ScreenInfo? {
        screens.first { $0.frame.contains(point) } ?? screens.first
    }
}

/// Whether macOS lets the app capture the screen. macOS keeps the answer; the app only reads it, and asks
/// only when the user presses the button that says so.
@MainActor
enum Permission {
    enum State: String {
        case granted, denied
    }

    /// How many times macOS was asked in this run, so a check can tell that nothing asks by itself.
    private(set) static var requests = 0

    /// Debug: DOTSNAP_PERMISSION=denied stands in for macOS's answer in a scratch home.
    private static let pretended: State? = {
        guard App.scratchHome != nil, !App.realScreen else { return nil }
        return State(rawValue: App.environment["DOTSNAP_PERMISSION"] ?? "") ?? .granted
    }()
    /// For checks: an answer that changes during a run.
    static var override: State?

    static var state: State {
        if let override { return override }
        if let pretended { return pretended }
        return CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    /// Whether macOS was asked before, in this run or an earlier one. It shows its question once: from then
    /// on the switch is in System Settings.
    static var wasAsked: Bool { Preferences.shared.note("askedScreen") as? Bool ?? false }

    /// Brings up macOS's own question, the first time. After a no it does nothing: the switch is in System
    /// Settings from then on.
    static func ask() {
        requests += 1
        Preferences.shared.setNote(true, for: "askedScreen")
        guard App.scratchHome == nil || App.realScreen else { return }
        CGRequestScreenCaptureAccess()
    }

    static func openSystemSettings() {
        guard App.scratchHome == nil, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// The Mac's real screen, through ScreenCaptureKit.
@MainActor
final class LiveScreen: ScreenSource {
    func screens() -> [ScreenInfo] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            return ScreenInfo(id: id, name: screen.localizedName, frame: CGDisplayBounds(id), scale: screen.backingScaleFactor)
        }
    }

    func windows() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let own = Int(getpid())
        return list.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  (entry[kCGWindowOwnerPID as String] as? Int) != own,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let id = entry[kCGWindowNumber as String] as? UInt32,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 40, frame.height >= 40 else { return nil }
            return WindowInfo(id: id, app: entry[kCGWindowOwnerName as String] as? String ?? "", title: entry[kCGWindowName as String] as? String ?? "", frame: frame)
        }
    }

    func pointer() -> CGPoint {
        let place = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: place.x, y: height - place.y)
    }

    /// The app's own windows that must not be in a picture of the screen: everything but pinned pictures,
    /// which are there to be seen.
    static var hidden: () -> Set<UInt32> = { [] }

    func grab(_ screen: ScreenInfo) async throws -> CGImage { try await grab(screen, from: ScreenList()) }

    func grab(_ screen: ScreenInfo, from list: ScreenList) async throws -> CGImage {
        try await list.picture(ifServes: { $0.serves(screen, screens: screens(), hidden: Self.hidden()) }, ask: listed) { listed in
            guard let content = listed.content, let display = content.displays.first(where: { $0.displayID == screen.id }) else { throw CaptureError.noScreen }
            let hidden = Self.hidden()
            let own = content.windows.filter { hidden.contains($0.windowID) }
            return try await take(SCContentFilter(display: display, excludingWindows: own), whole(screen))
        }
    }

    private func listed() async throws -> ScreenList.Listed {
        let screens = screens(), hidden = Self.hidden()
        let content = try await content()
        return ScreenList.Listed(content: content, screens: screens, hidden: hidden, displays: Set(content.displays.map(\.displayID)))
    }

    /// One screen the way a capture takes it, but with every window left out except the ones named: the
    /// desktop, the menu bar and the Dock are windows too. Only the screen check uses it, on windows it puts
    /// up itself.
    func grab(_ screen: ScreenInfo, leavingOutAllBut windows: Set<UInt32>) async throws -> CGImage {
        let content = try await content()
        guard let display = content.displays.first(where: { $0.displayID == screen.id }) else { throw CaptureError.noScreen }
        guard windows.allSatisfy({ id in content.windows.contains { $0.windowID == id } }) else { throw CaptureError.windowGone }
        return try await take(SCContentFilter(display: display, excludingWindows: content.windows.filter { !windows.contains($0.windowID) }), whole(screen))
    }

    private func whole(_ screen: ScreenInfo) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int((screen.frame.width * screen.scale).rounded())
        configuration.height = Int((screen.frame.height * screen.scale).rounded())
        // The whole screen, said outright. Left to itself the picture starts at the top left of whatever is
        // in it, which is the screen's own corner only while something covers all of it (seen on the real
        // screen: a lone window came out in the corner of the picture).
        configuration.sourceRect = CGRect(origin: .zero, size: screen.frame.size)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        return configuration
    }

    func grab(_ window: WindowInfo) async throws -> CGImage {
        let content = try await content()
        guard let found = content.windows.first(where: { $0.windowID == window.id }) else { throw CaptureError.windowGone }
        let filter = SCContentFilter(desktopIndependentWindow: found)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int((filter.contentRect.width * scale).rounded())
        configuration.height = Int((filter.contentRect.height * scale).rounded())
        configuration.showsCursor = false
        configuration.captureResolution = .best
        // The window alone, clear outside its corners. Its shadow is drawn by the app when one is wanted.
        configuration.ignoreShadowsSingleWindow = true
        configuration.shouldBeOpaque = false
        return try await take(filter, configuration)
    }

    private func content() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Permission.state == .granted ? CaptureError.failed(error.localizedDescription) : CaptureError.notAllowed
        }
    }

    private func take(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws -> CGImage {
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
    }
}

/// What is done to a picture between the screen and the history.
enum Trim {
    /// The part of a screen's picture under a rectangle given in points from the screen's top left. Whole
    /// pixels: the rectangle grows to the pixels it touches.
    static func crop(_ picture: CGImage, to rect: CGRect, scale: CGFloat) -> CGImage? {
        let pixels = pixelRect(rect, scale: scale).intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return picture.cropping(to: pixels)
    }

    static func pixelRect(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let left = (rect.minX * scale).rounded(.down), top = (rect.minY * scale).rounded(.down)
        let right = (rect.maxX * scale).rounded(.up), bottom = (rect.maxY * scale).rounded(.up)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// How far a window's drawn shadow reaches, in points: to the sides, above and below.
    static let shadowSide: CGFloat = 44
    static let shadowTop: CGFloat = 30
    static let shadowBottom: CGFloat = 58

    /// A window's picture with a soft shadow under it, the way macOS shows a window.
    static func shadowed(_ window: CGImage, scale: CGFloat) -> CGImage? {
        let width = CGFloat(window.width) / scale, height = CGFloat(window.height) / scale
        let size = CGSize(width: width + shadowSide * 2, height: height + shadowTop + shadowBottom)
        return Dots.bitmap(size: size, scale: scale) { context in
            let rect = CGRect(x: shadowSide, y: shadowTop, width: width, height: height)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 24 * scale, color: RGB.black.cg(0.42))
            Render.put(window, in: rect, context)
            context.restoreGState()
        }
    }
}

extension NSWindow {
    /// The number the window server knows the window by, or nil while it has none. AppKit says -1 or 0
    /// for a window that is not on the screen, however visible it calls itself.
    var screenNumber: UInt32? {
        let number = windowNumber
        return number > 0 ? UInt32(exactly: number) : nil
    }
}
