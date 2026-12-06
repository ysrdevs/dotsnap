import AppKit
import Carbon.HIToolbox

/// Shortcuts that work in every app, through the system's own table of hot keys. That table needs no
/// permission: macOS tells the app only that its own shortcut was pressed, never what else is typed.
@MainActor
enum Hotkeys {
    /// How a shortcut stands after `apply`.
    enum Standing: Equatable {
        case none
        case on
        /// macOS would not give it: another app has it.
        case taken
    }

    private(set) static var standing: [CaptureMode: Standing] = [:]
    /// What pressing a shortcut does. Set once at launch.
    static var fire: (CaptureMode) -> Void = { _ in }
    /// Shortcuts stay quiet while one is being typed into a settings field.
    static var paused = false

    private static var registered: [CaptureMode: EventHotKeyRef] = [:]
    private static var handler: EventHandlerRef?
    /// How many shortcuts macOS is holding for the app. For checks: none in a scratch home.
    static var held: Int { registered.count }
    private static let signature: OSType = 0x4453_4E50 // "DSNP"

    /// A scratch home takes no key from the Mac: what would be asked for is only written down.
    private static let pretend = App.scratchHome != nil
    private(set) static var pretended: [CaptureMode: Shortcut] = [:]
    /// Debug: a made-up Mac where one shortcut already belongs to another app.
    static var pretendTaken: Set<Shortcut> = []

    /// Takes up the shortcuts as the settings now have them.
    static func apply() {
        release()
        let wanted = Preferences.shared.shortcuts
        var seen = Set<Shortcut>()
        for mode in CaptureMode.allCases {
            guard let found = wanted[mode], let shortcut = found, shortcut.isUsable else {
                standing[mode] = Standing.none
                continue
            }
            // The same keys twice: the first way to capture keeps them.
            guard seen.insert(shortcut).inserted else {
                standing[mode] = .taken
                continue
            }
            standing[mode] = register(shortcut, for: mode) ? .on : .taken
        }
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }

    /// Lets go of every shortcut.
    static func release() {
        for (_, reference) in registered { UnregisterEventHotKey(reference) }
        registered = [:]
        pretended = [:]
        standing = [:]
    }

    private static func register(_ shortcut: Shortcut, for mode: CaptureMode) -> Bool {
        if pretend {
            guard !pretendTaken.contains(shortcut) else { return false }
            pretended[mode] = shortcut
            return true
        }
        installHandler()
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: UInt32(CaptureMode.allCases.firstIndex(of: mode) ?? 0))
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, id, GetEventDispatcherTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        registered[mode] = reference
        return true
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            let index = Int(id.id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Hotkeys.pressed(index) }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// A shortcut was pressed. Also what a check calls in place of a key.
    static func pressed(_ index: Int) {
        guard !paused, CaptureMode.allCases.indices.contains(index) else { return }
        fire(CaptureMode.allCases[index])
    }

    /// Sets one way's shortcut, or takes it away, and takes up the change.
    static func set(_ shortcut: Shortcut?, for mode: CaptureMode) {
        var all = Preferences.shared.shortcuts
        all[mode] = shortcut
        Preferences.shared.shortcuts = all
        apply()
    }

    /// The shortcut a way to capture has, when it is working.
    static func shortcut(for mode: CaptureMode) -> Shortcut? {
        guard standing[mode] == .on else { return nil }
        return Preferences.shared.shortcuts[mode] ?? nil
    }
}

extension Notification.Name {
    static let shortcutsChanged = Notification.Name("DotsnapShortcutsChanged")
}
