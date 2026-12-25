import AppKit
import ServiceManagement

/// Opening at login, through macOS's own list of login items. The list is only ever changed by a click on
/// the switch; looking at it changes nothing and asks the user nothing.
///
/// macOS takes a moment to say what is in its list, so the switch and the menu show what it said last, and it
/// is asked again in the background each time they are looked at. A click waits for the answer of that moment.
@MainActor
enum LoginItem {
    enum State: Equatable {
        case off
        case on
        /// Asked for, and waiting for the user to allow it in System Settings.
        case needsApproval
    }

    /// Posted when `state` is something else than before.
    static let changed = Notification.Name("LoginItemChanged")

    /// What the list was asked to become in this run, so a check can tell that opening a window never asks.
    private(set) static var wishes: [Bool] = []
    static var requests: Int { wishes.count }

    /// Debug: in a scratch home, DOTSNAP_LOGIN=on or approval shows the switch as it looks in that state, for
    /// a picture. Nothing is asked of macOS for it.
    private static let pretended: State? = {
        guard App.scratchHome != nil else { return nil }
        switch App.environment["DOTSNAP_LOGIN"] {
        case "on": return .on
        case "approval": return .needsApproval
        default: return nil
        }
    }()

    /// What macOS said last, at no cost. Nil until it has answered once: until then there is nothing to click.
    private(set) static var state: State? = pretended {
        didSet { if state != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }

    /// Asks macOS and waits for the answer. A check puts its own answer here.
    nonisolated(unsafe) static var ask: @Sendable () -> State = {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    private static var looking = false
    private static var lookAgain = false
    /// How many answers were waited for. One asked for in the background before that is older, and dropped.
    private static var waits = 0

    /// Asks macOS in the background, and says so if the answer is a new one. One question at a time: however
    /// often this is called meanwhile, one more follows, as the running one may have missed the latest change.
    static func look() {
        guard pretended == nil else { return }
        guard !looking else { lookAgain = true; return }
        looking = true
        let mine = waits, ask = Self.ask
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = ask()
            DispatchQueue.main.async {
                looking = false
                if mine == waits { state = answer }
                if lookAgain { lookAgain = false; look() }
            }
        }
    }

    /// The answer of this moment, waited for.
    private static func fresh() -> State {
        if let pretended { return pretended }
        waits += 1
        let answer = ask()
        state = answer
        return answer
    }

    /// A click on the switch or on the line in the menu. It was meant for what was shown: if macOS says
    /// something else by now, the list is left alone and the click only shows how things are.
    static func click() {
        guard let shown = state else { return }
        let now = fresh()
        if now == .needsApproval {
            openSystemSettings()
        } else if now == shown {
            set(now == .off)
            _ = fresh()
        }
    }

    /// Adds the app to the login items or takes it out. Returns what went wrong, in words, or nil.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        wishes.append(on)
        // A test run lives in a scratch folder and must leave the real list alone, whatever it clicks.
        guard App.scratchHome == nil else { return "Not changed in a test run" }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// How many times a click led to System Settings, for checks.
    private(set) static var settingsOpened = 0

    static func openSystemSettings() {
        settingsOpened += 1
        guard App.scratchHome == nil else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}
