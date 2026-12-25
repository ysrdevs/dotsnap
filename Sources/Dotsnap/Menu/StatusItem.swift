import AppKit

/// The menu of the menu bar item: the three ways to capture, the newest capture, and the app's own choices.
@MainActor
enum AppMenu {
    static func build() -> NSMenu {
        let menu = NSMenu()
        fill(menu)
        return menu
    }

    static func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        Sidebar.newItems().forEach { menu.addItem($0) }
        menu.addItem(.separator())
        let library = Library.shared
        let newest = library.shots.first
        menu.addItem(ActionItem("Copy Last Capture", enabled: newest != nil) {
            if let newest { Clipboard.copy(newest.id) }
        })
        menu.addItem(ActionItem("Pin Last Capture", enabled: newest != nil) {
            if let newest { PinController.shared.pin(newest.id) }
        })
        if !PinController.shared.pins.isEmpty {
            menu.addItem(ActionItem("Close All Pins") { PinController.shared.closeAll() })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Open \(App.name)") { MainWindow.shared.show(.capture) })
        menu.addItem(ActionItem("Settings…", key: ",") { MainWindow.shared.show(.settings) })
        let login = ActionItem("Open at Login") { LoginItem.click() }
        menu.addItem(login)
        self.login = login
        showLogin()
        LoginItem.look()
        let colour = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        let colours = NSMenu()
        colours.autoenablesItems = false
        for accent in Accent.allCases {
            colours.addItem(ActionItem(accent.title, checked: Preferences.shared.accent == accent) { choose(accent) })
        }
        colour.submenu = colours
        menu.addItem(colour)
        menu.addItem(.separator())
        menu.addItem(ActionItem(Updates.waitingVersion.map { "Update to \($0)…" } ?? "Check for Updates…") {
            Updates.check(byHand: true)
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("About \(App.name)") { AboutWindowController.shared.show() })
        menu.addItem(ActionItem("Quit \(App.name)", key: "q") { NSApp.terminate(nil) })
    }

    /// The line for opening at login in the menu filled last.
    private static weak var login: ActionItem?

    /// Shows what macOS said about opening at login, also in a menu that is open. Before it has said anything
    /// the line is grey.
    static func showLogin() {
        guard let login else { return }
        let state = LoginItem.state
        login.title = state == .needsApproval ? "Open at Login (allow it in System Settings)" : "Open at Login"
        login.state = state == .on || state == .needsApproval ? .on : .off
        login.isEnabled = state != nil
    }

    /// Lights the dots in another colour, everywhere at once.
    static func choose(_ accent: Accent) {
        Preferences.shared.accent = accent
        NotificationCenter.default.post(name: .lookChanged, object: nil)
        Updates.accentChanged()
    }
}

/// The item in the menu bar: a click opens its menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    static let shared = StatusItemController()

    private(set) var item: NSStatusItem?
    private let menu = NSMenu()

    /// Debug: a scratch home keeps a run out of the menu bar unless DOTSNAP_MENU=on asks for the item.
    static let disabled = App.environment["DOTSNAP_MENU"] == "off" || (App.scratchHome != nil && App.environment["DOTSNAP_MENU"] != "on")

    /// Puts the item in the menu bar or takes it out, as Settings say. Without it the shortcuts still take
    /// captures, and opening the app again shows its window.
    func apply() {
        if Preferences.shared.showsMenuBarIcon { install() } else { remove() }
    }

    func remove() {
        guard let item else { return }
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
    }

    func install() {
        guard !Self.disabled, item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.icon()
        item.button?.setAccessibilityLabel(App.name)
        item.button?.toolTip = App.name
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        AppMenu.fill(menu)
    }

    /// The four corners of a viewfinder in dots, with one dot in the middle. A template, so the menu bar inks
    /// it itself.
    static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            let pitch: CGFloat = 2.6, dot: CGFloat = 1.9
            // Six places across and down; each corner is three dots: the corner itself and one along each side.
            let start = (18 - pitch * 5) / 2
            func put(_ column: Int, _ row: Int, size: CGFloat = dot) {
                let x = start + CGFloat(column) * pitch, y = start + CGFloat(row) * pitch
                NSBezierPath(ovalIn: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)).fill()
            }
            for (column, row) in [(0, 0), (1, 0), (0, 1), (5, 0), (4, 0), (5, 1), (0, 5), (1, 5), (0, 4), (5, 5), (4, 5), (5, 4)] {
                put(column, row)
            }
            let middle = NSBezierPath(ovalIn: CGRect(x: 9 - 2.1, y: 9 - 2.1, width: 4.2, height: 4.2))
            middle.fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
