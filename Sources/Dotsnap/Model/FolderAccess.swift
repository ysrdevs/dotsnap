import AppKit

/// macOS asks before an app may put files into the Desktop, Documents or Downloads folder. There is no way to
/// find out what it will say without bringing its question up, so the answer is known only once it was asked.
@MainActor
enum FolderAccess {
    enum State: String {
        /// The folder is not one macOS guards: nothing to allow.
        case free
        /// macOS has not been asked yet.
        case unasked
        case granted, denied
    }

    /// How many times macOS was asked in this run, so a check can tell that nothing asks by itself.
    private(set) static var requests = 0
    /// For checks: an answer that changes during a run.
    static var override: State?

    /// Debug: DOTSNAP_FILES=granted, denied or free stands in for macOS's answer in a scratch home, where
    /// the folder captures are saved in is made out to be the Desktop.
    private static let pretended = State(rawValue: App.environment["DOTSNAP_FILES"] ?? "") ?? .unasked

    nonisolated private static let guardedFolders: [(name: String, directory: FileManager.SearchPathDirectory)] = [
        ("Desktop", .desktopDirectory), ("Documents", .documentDirectory), ("Downloads", .downloadsDirectory),
    ]

    /// The guarded folder a place is, or is inside: its name and where it is.
    nonisolated static func guarded(_ folder: URL) -> (name: String, root: URL)? {
        let path = folder.standardizedFileURL.path
        for entry in guardedFolders {
            guard let root = FileManager.default.urls(for: entry.directory, in: .userDomainMask).first?.standardizedFileURL else { continue }
            if path == root.path || path.hasPrefix(root.path + "/") { return (entry.name, root) }
        }
        return nil
    }

    /// The name of the guarded folder captures are saved in, when they are saved in one.
    static var name: String? {
        if App.scratchHome != nil { return state == .free ? nil : "Desktop" }
        return guarded(Preferences.shared.saveFolder)?.name
    }

    static var state: State {
        if let override { return override }
        if App.scratchHome != nil { return pretended }
        guard let place = guarded(Preferences.shared.saveFolder) else { return .free }
        guard asked.contains(place.name) else { return .unasked }
        return reachable(place.root) ? .granted : .denied
    }

    private static var asked: [String] { Preferences.shared.note("askedFolders") as? [String] ?? [] }

    /// Notes that macOS has been asked about the guarded folder a place is in: by the button, or by a save.
    static func noteAsked(_ folder: URL) {
        guard App.scratchHome == nil, let place = guarded(folder), !asked.contains(place.name) else { return }
        Preferences.shared.setNote(asked + [place.name], for: "askedFolders")
    }

    /// Whether a folder can be looked into. For a guarded folder macOS answers from what the user chose, and
    /// brings up its question if it never asked. Nothing in the folder is read beyond that it can be.
    nonisolated static func reachable(_ folder: URL) -> Bool {
        guard let directory = opendir(folder.path) else { return false }
        errno = 0
        let first = readdir(directory)
        let fine = first != nil || errno == 0
        closedir(directory)
        return fine
    }

    /// Brings up macOS's question about the folder captures are saved in, the first time, and says when
    /// there is an answer.
    static func ask(then done: @escaping () -> Void) {
        requests += 1
        guard App.scratchHome == nil, let place = guarded(Preferences.shared.saveFolder) else {
            done()
            return
        }
        noteAsked(place.root)
        // macOS holds the call until the user has answered, so it is not made on the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            _ = reachable(place.root)
            DispatchQueue.main.async { done() }
        }
    }

    static func openSystemSettings() {
        guard App.scratchHome == nil, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") else { return }
        NSWorkspace.shared.open(url)
    }
}
