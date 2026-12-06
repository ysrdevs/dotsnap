import AppKit

/// Ways to look at updates without waiting for one.
///
///     Dotsnap --update-check
///     DOTSNAP_HOME=<scratch> DOTSNAP_UPDATE_DEMO=long DOTSNAP_CAPTURE_UPDATE=out.png Dotsnap
///     DOTSNAP_HOME=<scratch> Dotsnap --self-test update
@MainActor
enum UpdateDebug {
    /// True when this run is one of the two above and not the app proper.
    static func runIfAsked() -> Bool {
        if CommandLine.arguments.contains("--update-check") {
            Task { @MainActor in
                print(await answer())
                exit(0)
            }
            return true
        }
        if let path = App.environment["DOTSNAP_CAPTURE_UPDATE"] {
            guard App.scratchHome != nil else {
                print("Set DOTSNAP_HOME to a scratch folder first.")
                exit(2)
            }
            capture(to: path)
            return true
        }
        return false
    }

    /// What GitHub says the newest version is, and whether this copy would offer it, in one line. Asks;
    /// installs nothing and remembers nothing.
    static func answer() async -> String {
        let mine = "this copy \(AppVersion.running)"
        do {
            guard let release = try await UpdateFeed.latest() else {
                return "newest none · \(mine) · nothing has been published yet"
            }
            let newer = AppVersion(release.version).map { $0 > AppVersion.running } ?? false
            let size = release.size.map { " · \(Words.size($0))" } ?? ""
            return "newest \(release.version) · \(mine) · \(newer ? "would be offered" : "nothing to offer")\(size) · \(release.image.absoluteString)"
        } catch {
            return "newest unknown · \(mine) · \(error.localizedDescription)"
        }
    }

    /// DOTSNAP_CAPTURE_UPDATE=path: the update window with a made-up release, as a picture. With
    /// DOTSNAP_UPDATE_DEMO the state it is in; `long` is a release with a great deal to say.
    private static func capture(to path: String) {
        let controller = UpdateWindowController.shared
        controller.show(quietly: true, offScreen: true)
        let wait = Double(App.environment["DOTSNAP_CAPTURE_DELAY"] ?? "") ?? 0.8
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            guard let view = controller.view else {
                print("CAPTURE FAILED")
                exit(1)
            }
            view.layoutSubtreeIfNeeded()
            // DOTSNAP_UPDATE_SCROLL=<points>: the notes scrolled that far down, to see the rest of a long release.
            if let down = App.environment["DOTSNAP_UPDATE_SCROLL"].flatMap(Double.init) { view.debugScroll(CGFloat(down)) }
            let plain = App.environment["DOTSNAP_BACKDROP"] == "none"
            let ok = Capture.write(view, to: path, backdrop: !plain)
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }
}
