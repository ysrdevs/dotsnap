import AppKit
import ServiceManagement

/// Opening at login, through macOS's own list of login items. The list is only ever changed by a click on
/// the switch; looking at it changes nothing and asks the user nothing.
@MainActor
enum LoginItem {
    enum State: Equatable {
        case off
        case on
        /// Asked for, and waiting for the user to allow it in System Settings.
        case needsApproval
    }

    /// How many times the list was asked to change in this run, so a check can tell that opening a window
    /// never does.
    private(set) static var requests = 0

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

    static var state: State {
        if let pretended { return pretended }
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Adds the app to the login items or takes it out. Returns what went wrong, in words, or nil.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        requests += 1
        // A test run lives in a scratch folder and must leave the real list alone, whatever it clicks.
        guard App.scratchHome == nil else { return "Not changed in a test run" }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openSystemSettings() {
        guard App.scratchHome == nil else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}
