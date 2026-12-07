import AppKit

/// Where the app keeps what it must remember, and what it is called.
enum App {
    static let name = "Dotsnap"
    static let bundleID = "com.ysr.dotsnap"
    /// Where the app's code and releases are, as owner/name on GitHub.
    static let repository = "ysrdevs/dotsnap"

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static let environment = ProcessInfo.processInfo.environment

    /// Debug: DOTSNAP_HOME=<folder> keeps a run's settings and captures in that folder, away from the real ones,
    /// shows a made-up screen in place of the Mac's own, and keeps every window far off screen. Every automated
    /// run sets it.
    static let scratchHome: URL? = environment["DOTSNAP_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Debug: with DOTSNAP_HOME, `--real-screen` takes pictures of the real screen all the same. Only the
    /// screen check uses it, and only on a window it puts up itself.
    static let realScreen = CommandLine.arguments.contains("--real-screen")

    /// A folder of the app's own, for files it must keep: the scratch home in a test run.
    static let home: URL = {
        let folder = scratchHome ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}

/// Settings as keys and values: the user's defaults, or a file in the scratch folder for a test run.
final class SettingsStore {
    private let defaults: UserDefaults?
    private let file: URL?
    private var values: [String: Any] = [:]

    init() {
        if let scratch = App.scratchHome {
            defaults = nil
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            file = scratch.appendingPathComponent("settings.plist")
            if let data = try? Data(contentsOf: file!), let read = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                values = read
            }
        } else {
            defaults = .standard
            file = nil
        }
    }

    func object(_ key: String) -> Any? {
        defaults?.object(forKey: key) ?? values[key]
    }

    func set(_ value: Any?, for key: String) {
        if let defaults {
            defaults.set(value, forKey: key)
            return
        }
        values[key] = value
        if let file, let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// The kinds of file a capture is saved as.
enum FileFormat: String, CaseIterable {
    case png, jpeg

    var title: String { self == .png ? "PNG" : "JPEG" }
    var ext: String { self == .png ? "png" : "jpg" }
}

/// Everything the user can choose. A change is kept at once.
///
/// Debug: DOTSNAP_SET="key=value,key=value" sets choices for one run without keeping them.
final class Preferences {
    static let shared = Preferences()

    private let store = SettingsStore()
    private var overrides: [String: String] = [:]

    private init() {
        for pair in (App.environment["DOTSNAP_SET"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { overrides[parts[0]] = parts[1] }
        }
    }

    private func flag(_ key: String, _ fallback: Bool) -> Bool {
        overrides[key].map { $0 == "true" } ?? (store.object(key) as? Bool ?? fallback)
    }

    var accent: Accent {
        get { Accent(rawValue: overrides["accent"] ?? store.object("accent") as? String ?? "") ?? .violet }
        set { store.set(newValue.rawValue, for: "accent") }
    }

    /// Whether the app asks GitHub once a day which version is the newest.
    var checksForUpdates: Bool {
        get { flag("checksForUpdates", true) }
        set { store.set(newValue, for: "checksForUpdates") }
    }

    /// Whether a new capture goes to the clipboard at once.
    var copiesAfterCapture: Bool {
        get { flag("copiesAfterCapture", true) }
        set { store.set(newValue, for: "copiesAfterCapture") }
    }

    /// Whether a new capture is written to the folder at once.
    var savesAfterCapture: Bool {
        get { flag("savesAfterCapture", false) }
        set { store.set(newValue, for: "savesAfterCapture") }
    }

    /// Whether a new capture shows up small in the corner of the screen for a few seconds.
    var showsCard: Bool {
        get { flag("showsCard", true) }
        set { store.set(newValue, for: "showsCard") }
    }

    /// Whether the app has its item in the menu bar.
    var showsMenuBarIcon: Bool {
        get { flag("showsMenuBarIcon", true) }
        set { store.set(newValue, for: "showsMenuBarIcon") }
    }

    /// Whether a captured window is given a soft shadow.
    var windowShadow: Bool {
        get { flag("windowShadow", true) }
        set { store.set(newValue, for: "windowShadow") }
    }

    var format: FileFormat {
        get { FileFormat(rawValue: overrides["format"] ?? store.object("format") as? String ?? "") ?? .png }
        set { store.set(newValue.rawValue, for: "format") }
    }

    static let historyChoices = [20, 50, 100]

    /// How many captures the history keeps.
    var historyLimit: Int {
        get { overrides["historyLimit"].flatMap(Int.init) ?? (store.object("historyLimit") as? Int ?? 50) }
        set { store.set(newValue, for: "historyLimit") }
    }

    /// Where captures are saved: the Desktop, like macOS's own, until another folder is chosen.
    var saveFolder: URL {
        get {
            if let scratch = App.scratchHome { return scratch.appendingPathComponent("Saved", isDirectory: true) }
            if let chosen = store.object("saveFolder") as? String { return URL(fileURLWithPath: chosen, isDirectory: true) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        }
        set { store.set(newValue.path, for: "saveFolder") }
    }

    /// The shortcut of each way to capture. A way with no shortcut is kept as an empty entry, so that taking
    /// one away is remembered and the default does not come back.
    var shortcuts: [CaptureMode: Shortcut?] {
        get {
            var result: [CaptureMode: Shortcut?] = [:]
            let saved = store.object("shortcuts") as? [String: String] ?? [:]
            for mode in CaptureMode.allCases {
                if let text = saved[mode.rawValue] {
                    result[mode] = Shortcut(saved: text)
                } else {
                    result[mode] = mode.defaultShortcut
                }
            }
            return result
        }
        set {
            var saved: [String: String] = [:]
            for (mode, shortcut) in newValue { saved[mode.rawValue] = shortcut?.saved ?? "" }
            store.set(saved, for: "shortcuts")
        }
    }

    /// What the drawing tools were last set to, so the next capture starts the same way.
    var ink: Ink {
        get { Ink(rawValue: overrides["ink"] ?? store.object("ink") as? String ?? "") ?? .red }
        set { store.set(newValue.rawValue, for: "ink") }
    }

    var weight: Int {
        get { min(max(store.object("weight") as? Int ?? 2, 1), 3) }
        set { store.set(newValue, for: "weight") }
    }

    var hideStyle: Mark.HideStyle {
        get { Mark.HideStyle(rawValue: store.object("hideStyle") as? String ?? "") ?? .pixelate }
        set { store.set(newValue.rawValue, for: "hideStyle") }
    }

    /// Whether the page that greets a new user, and says what macOS will ask about, has been seen through.
    var welcomed: Bool {
        get { flag("welcomed", false) }
        set { store.set(newValue, for: "welcomed") }
    }

    /// Things the app notes for itself, such as when it last looked for a new version.
    func note(_ key: String) -> Any? { store.object(key) }
    func setNote(_ value: Any?, for key: String) { store.set(value, for: key) }
}
