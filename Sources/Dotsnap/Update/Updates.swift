import AppKit

/// New versions: the daily look for one, and the window that offers it.
@MainActor
enum Updates {
    static let model = UpdateModel()

    /// Called once at launch: looks for a new version once a day while the setting is on.
    static func start() {
        model.present = { quietly in UpdateWindowController.shared.show(quietly: quietly) }
        // A made-up state asked for by hand is there to be looked at.
        if UpdateModel.demo != nil { model.present(true) }
        model.start()
    }

    /// Looks now. By hand, the answer is shown whatever it is; otherwise only a newer version brings up the window.
    static func check(byHand: Bool) {
        model.present = { quietly in UpdateWindowController.shared.show(quietly: quietly) }
        if !byHand {
            model.lookQuietly()
        } else if model.waiting {
            model.present(false)
        } else {
            model.check()
        }
    }

    /// The newer version that is known and not yet installed, for a menu that wants to say so.
    static var waitingVersion: String? { model.waiting ? model.release?.version : nil }

    /// The lit colour changed: an open window takes it up.
    static func accentChanged() {
        UpdateWindowController.shared.refresh()
    }
}

/// Whether a newer version is out, and installing it when the person says so.
///
/// Once a day, unless that is switched off in the menu, the app asks GitHub for the newest release. A newer one
/// brings up a window that says what is new; nothing is downloaded until Install is pressed there.
@MainActor
final class UpdateModel {
    enum Phase: Equatable {
        /// Nothing has been asked yet.
        case idle
        case checking
        case current
        /// `release` is newer than this copy.
        case available
        case downloading(Double)
        case verifying
        /// The new copy is in place and the app is about to start again.
        case restarting
        /// The new version is checked and waiting as a disk image: this copy cannot replace itself.
        case byHand(String)
        case failed(String)
    }

    private(set) var phase: Phase = .idle { didSet { if phase != oldValue { changed() } } }
    private(set) var release: UpdateRelease?
    private(set) var checkedAt: Date?
    /// Shows the update window. `quietly` when nobody asked: the window comes up without taking the keyboard.
    var present: (_ quietly: Bool) -> Void = { _ in }
    /// Called whenever there is something new to show.
    var changed: () -> Void = {}

    private var work: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var image: URL?
    private var skipped: String?

    /// For the checks, which point a model at a feed, an app and an ending of their own, all in a scratch
    /// folder: where the newest release is read from (nil is the usual place), which app is replaced, and what
    /// happens once the new copy is in its place.
    var source: URL?
    var destination = Bundle.main.bundleURL
    var restart: @MainActor (URL) async -> Void = { app in
        UpdateInstaller.relaunch(app)
        // Long enough for the window to say what is happening.
        try? await Task.sleep(for: .seconds(0.8))
        NSApp.terminate(nil)
    }

    /// A run against a made-up feed saves nothing: not when it last asked, not what was skipped.
    private var temporary: Bool { source != nil || UpdateFeed.override != nil || UpdateModel.demo != nil }

    /// Debug: DOTSNAP_UPDATE_DEMO=available|long|downloading|verifying|restarting|failed|byhand|current|checking|unreachable
    /// shows that state with a made-up release, for captures. Nothing is asked and nothing can be installed.
    /// A picture of the window (DOTSNAP_CAPTURE_UPDATE) is always of a made-up release.
    static let demo = App.environment["DOTSNAP_UPDATE_DEMO"] ?? (App.environment["DOTSNAP_CAPTURE_UPDATE"] != nil ? "available" : nil)
    /// A test run asks GitHub nothing by itself: it reads a made-up feed or none at all.
    static let offline = App.scratchHome != nil && UpdateFeed.override == nil
    private static let every: TimeInterval = 86_400

    init() {
        let preferences = Preferences.shared
        checkedAt = temporary ? nil : preferences.note("updateCheckedAt") as? Date
        skipped = temporary ? nil : preferences.note("updateSkipped") as? String
        if let demo = Self.demo { showDemo(demo) }
    }

    /// A newer version is known and has not been installed.
    var waiting: Bool {
        guard release != nil else { return false }
        switch phase {
        case .idle, .checking, .current: return false
        default: return true
        }
    }

    /// Downloading, checking or restarting: not the moment to ask again or to close up.
    var busy: Bool {
        switch phase {
        case .downloading, .verifying, .restarting: return true
        default: return false
        }
    }

    /// Starts the daily look. The first is a little after launch, so that a Mac that has just woken has its
    /// connection back; one that fails is tried again within the hour. In between there is one sleeping task
    /// and nothing else: it wakes when the next look is due, or after an hour when the last one failed or the
    /// setting was off.
    func start() {
        guard clock == nil, Self.demo == nil, !Self.offline || source?.isFileURL == true else { return }
        let madeUp = source != nil || UpdateFeed.override != nil
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(madeUp ? 1 : 20))
            while !Task.isCancelled {
                guard let self else { return }
                if Preferences.shared.checksForUpdates, self.due, !self.busy, self.phase != .checking { await self.look(asked: false) }
                let wait = self.checkedAt.map { Self.every - Date().timeIntervalSince($0) } ?? 0
                try? await Task.sleep(for: .seconds(min(max(wait, 3600), Self.every)))
            }
        }
    }

    /// Ends the daily look.
    func stop() {
        clock?.cancel()
        clock = nil
    }

    private var due: Bool {
        checkedAt.map { Date().timeIntervalSince($0) >= Self.every } ?? true
    }

    /// Asks now, because somebody pressed the button, and shows the answer whatever it is.
    func check() {
        guard !busy, phase != .checking, Self.demo == nil else { present(false); return }
        present(false)
        Task { await look(asked: true) }
    }

    /// Asks now without anybody having asked: a newer version brings up the window, anything else is silent.
    func lookQuietly() {
        guard !busy, phase != .checking, Self.demo == nil else { return }
        Task { await look(asked: false) }
    }

    private func look(asked: Bool) async {
        let source = self.source ?? UpdateFeed.source
        if Self.offline, !source.isFileURL {
            if asked { phase = .failed("This is a test run, which does not ask GitHub.") }
            return
        }
        let before = phase
        if asked || !waiting { phase = .checking }
        do {
            let found = try await UpdateFeed.latest(from: source)
            checkedAt = Date()
            if !temporary { Preferences.shared.setNote(checkedAt, for: "updateCheckedAt") }
            if let found, let version = AppVersion(found.version), version > AppVersion.running {
                release = found
                phase = .available
                changed()
                if asked || found.version != skipped { present(!asked) }
                // Debug: with a made-up feed, DOTSNAP_UPDATE_AUTO=1 presses Install as well, for a test of the whole way.
                if UpdateFeed.override != nil, App.environment["DOTSNAP_UPDATE_AUTO"] == "1" { install() }
            } else {
                release = nil
                phase = .current
            }
        } catch {
            // A look nobody asked for fails quietly and is tried again later.
            phase = asked ? .failed(error.localizedDescription) : (waiting ? before : .idle)
        }
    }

    /// Downloads the waiting version, checks it and, where the app can replace itself, does so and starts again.
    func install() {
        guard let release, work == nil, Self.demo == nil else { return }
        phase = .downloading(0)
        let destination = destination
        work = Task { [weak self] in
            do {
                let prepared = try await UpdateInstaller.prepare(release, destination: destination, running: .running) { step in
                    Task { @MainActor in self?.report(step) }
                }
                guard let self else { return }
                self.work = nil
                switch prepared {
                case .byHand(let image, let why):
                    self.image = image
                    self.phase = .byHand(why)
                case .staged(let staged, let folder):
                    guard !Task.isCancelled else {
                        try? FileManager.default.removeItem(at: folder)
                        self.phase = .available
                        return
                    }
                    self.phase = .restarting
                    do {
                        try UpdateInstaller.swap(staged: staged, work: folder, destination: destination)
                    } catch {
                        try? FileManager.default.removeItem(at: folder)
                        self.phase = .failed("The new copy could not be put in place: \(error.localizedDescription)")
                        return
                    }
                    await self.restart(destination)
                }
            } catch {
                guard let self else { return }
                self.work = nil
                self.phase = error is CancellationError ? .available : .failed(error.localizedDescription)
            }
        }
    }

    private func report(_ step: UpdateInstaller.Step) {
        guard work != nil else { return }
        switch step {
        case .downloading(let fraction):
            if case .downloading(let shown) = phase, fraction - shown < 0.01, fraction < 1 { return }
            if case .downloading = phase { phase = .downloading(fraction) }
        case .checking:
            if case .downloading = phase { phase = .verifying }
        }
    }

    /// Stops a download or a check of one.
    func cancel() {
        work?.cancel()
    }

    /// Not this version: the daily look stops bringing it up. Asking by hand still finds it.
    func skip() {
        guard let release, !busy else { return }
        skipped = release.version
        if !temporary { Preferences.shared.setNote(release.version, for: "updateSkipped") }
    }

    /// Opens the checked disk image, for a copy that cannot replace itself.
    func openImage() {
        if let image { NSWorkspace.shared.open(image) }
    }

    func openPage() {
        NSWorkspace.shared.open(release?.page ?? UpdateFeed.releasesPage)
    }

    // MARK: Made-up states

    static let demoNotes = """
    Mark up faster, with less to click.

    ## New

    - **A new tool**: a spotlight that dims everything but what you drag over.
    - Hold `Option` and drag a mark to make a copy of it.
    - A pinned picture remembers its size.

    ## Fixed

    - A window with a sheet open is captured with its *sheet*.
    """

    static let demoLongNotes = """
    The biggest update yet: new tools, more kinds of file, and a good deal of polish.

    ## New

    - **A new tool** dims everything but what you drag over, and says how much it covers.
    - **Sharper small text**: text on a capture stays crisp at any size.
    - Hold `Option` and drag a mark to make a copy of it, or press the arrow keys to nudge it.
    - Double-click a numbered step to start the count from it.
    - A capture can be copied, marks and all.

    ## Better

    - A capture opens about twice as fast.
    - The window remembers its size when it is opened again.
    - Captures are listed newest first, and stay on the list when the app is opened again.
        - This holds for captures taken just before a crash as well.
    - Text being typed is given up with the Escape key.

    ## Fixed

    1. A window with a sheet open is captured with its *sheet*.
    2. A second screen that is plugged in is seen without opening the app again.
    3. The menu bar item shows its menu on every display.

    ### For the command line

    ```
    open -a Dotsnap
    Dotsnap --self-test
    ```

    Thanks to everybody who wrote in. More at [the release page](https://example.com/releases).
    """

    private func showDemo(_ state: String) {
        release = UpdateRelease(version: "9.9", notes: state == "long" ? Self.demoLongNotes : Self.demoNotes, page: UpdateFeed.releasesPage, image: UpdateFeed.releasesPage, size: 4_248_709)
        switch state {
        case "downloading": phase = .downloading(0.43)
        case "verifying": phase = .verifying
        case "restarting": phase = .restarting
        case "failed": phase = .failed(UpdateError.signature.localizedDescription)
        case "byhand": phase = .byHand("it may not change the folder it is in")
        case "current": release = nil; phase = .current
        case "checking": release = nil; phase = .checking
        case "unreachable": release = nil; phase = .failed(UpdateError.unreachable.localizedDescription)
        default: phase = .available
        }
    }
}
