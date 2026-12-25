import AppKit

/// When a capture chosen from one of the app's own menus may begin: once that menu is off the screen, so that
/// it is not in the picture.
///
/// A menu fades after its item was chosen, and macOS does not say when it is gone. So the list of windows on
/// screen is looked at. The capture goes on early only when that list is known to show the app's menus,
/// because this menu was seen in it, and then shows none for a few looks in a row. In every other case it
/// waits as long as it always did.
struct MenuWait {
    /// The longest a menu is waited for, in seconds.
    static let longest: TimeInterval = 0.35
    /// The time from one look to the next: a frame of an ordinary screen.
    static let step: TimeInterval = 1.0 / 60
    /// How many looks in a row have to show no menu. By the last of them the screen was drawn without it.
    static let enough = 3

    /// The menu was in the list at some time, open or fading.
    var seen: Bool
    private var clear = 0

    init(seen: Bool) { self.seen = seen }

    /// Takes in one look, and says whether the capture may begin. `open` is whether a menu is still being
    /// chosen from, `shown` whether the list has one, and `waited` the time since the item was chosen.
    mutating func look(open: Bool, shown: Bool, waited: TimeInterval) -> Bool {
        if shown { seen = true }
        clear = shown || open ? 0 : clear + 1
        return waited >= Self.longest || (seen && clear >= Self.enough)
    }
}

/// Follows the app's menus as they open and close.
@MainActor
final class MenuWatch {
    static let shared = MenuWatch()

    private(set) var isOpen = false
    /// The menu that is open, or was last, has been in the list of windows on screen.
    private(set) var seen = false
    private var closed: TimeInterval = 0

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Hears from AppKit when a menu opens and closes. Called once, at launch.
    func start() {
        for (name, opens) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { opens ? MenuWatch.shared.opened() : MenuWatch.shared.ended() }
            }
        }
    }

    /// A menu opened. It is looked for in the list until it is found there, for a second at most.
    func opened() {
        isOpen = true
        seen = false
        Task { @MainActor in
            for _ in 0..<20 where isOpen && !seen {
                try? await Task.sleep(for: .milliseconds(50))
                if isOpen, Screens.source.showsOwnMenu() { seen = true }
            }
        }
    }

    func ended() {
        isOpen = false
        closed = Self.now
    }

    /// Comes back when the menu an item was just chosen from is gone, or after `MenuWait.longest`.
    func gone() async {
        let start = Self.now
        // A menu that closed long ago says nothing about this choice: it was made with keys and no menu.
        var wait = MenuWait(seen: seen && (isOpen || start - closed < MenuWait.longest))
        while !wait.look(open: isOpen, shown: Screens.source.showsOwnMenu(), waited: Self.now - start) {
            let left = MenuWait.longest - (Self.now - start)
            try? await Task.sleep(for: .seconds(max(min(MenuWait.step, left), 0)), tolerance: .zero)
        }
    }
}
