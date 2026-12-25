import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: AppDelegate?
    private let captureMenu = NSMenu(title: "Capture")
    private let newMenu = NSMenu(title: "New Capture")

    /// Whether macOS opened the app at login, and not the user by hand: then no window is put in their way.
    private static var openedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// What the window opens on: the welcome page until it was seen through, then wherever it was.
    static var firstPane: RootView.Pane? { Preferences.shared.welcomed ? nil : .welcome }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        let atLogin = Self.openedAtLogin
        installMainMenu()
        Self.wire()
        if DebugTools.runIfAsked() { return }

        Exporter.emptyDragFolder()
        Library.shared.load()
        Hotkeys.apply()
        StatusItemController.shared.apply()
        Updates.start()
        // The first time, the window says what macOS will ask about and why. Nothing is asked until a button is pressed.
        if !atLogin { MainWindow.shared.show(Self.firstPane) }
    }

    /// Joins the parts: what a shortcut does, what happens to a new capture, and which of the app's own
    /// windows a picture of the screen leaves out. The checks run with the same wiring.
    static func wire() {
        Hotkeys.fire = { Capturer.start($0) }
        Capturer.needsPermission = { MainWindow.shared.show(.permission) }
        Capturer.taken = { shot, screen in
            // Whoever has taken a capture needs no welcome any more.
            if !Preferences.shared.welcomed { Preferences.shared.welcomed = true }
            // With the window open the capture is already in front of the user.
            // The window is looked for and not asked: asking makes it, which takes a moment.
            let isOpen = NSApp.windows.contains { $0 is StudioWindow && $0.isVisible }
            if Preferences.shared.showsCard, !isOpen { CardController.shared.show(shot, on: screen) }
        }
        // Pinned pictures are there to be seen, so they stay in. Everything else of the app's own stays out.
        LiveScreen.hidden = { own(NSApp.windows, leavingIn: PinController.shared.windowNumbers) }
    }

    /// The numbers of the windows a capture leaves out: those that can be seen, but for the pins.
    /// A window macOS has given no number is not on the screen, and is passed over: the menu bar item's
    /// window is one of those while the menu bar has no room for it or is hidden.
    static func own(_ windows: [NSWindow], leavingIn pins: Set<UInt32>) -> Set<UInt32> {
        Set(windows.filter(\.isVisible).compactMap(\.screenNumber)).subtracting(pins)
    }

    /// The app is on its way out, and its windows with it.
    private(set) static var quitting = false

    func applicationWillTerminate(_ notification: Notification) {
        Self.quitting = true
        defer { Self.quitting = false }
        MainWindow.shared.root.editor.canvas.endTyping(keep: true)
        Capturer.settle()
        Hotkeys.release()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again while it runs shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindow.shared.show()
        return false
    }

    /// What the Capture menu holds for the capture that is open.
    static func captureItems() -> [NSMenuItem] {
        let pane = MainWindow.shared.root.editor
        let open = MainWindow.shared.isOpen && !pane.isHidden && pane.editor != nil
        var items: [NSMenuItem] = [
            ActionItem("Save", enabled: open, key: "s") { pane.savePicture(nil) },
            ActionItem("Pin", enabled: open, key: "p") { pane.pinPicture() },
            .separator(),
            ActionItem("Zoom In", enabled: open && pane.canvas.zoom < pane.canvas.most, key: "+") { pane.canvas.zoomIn() },
            ActionItem("Zoom Out", enabled: open && pane.canvas.isZoomed, key: "-") { pane.canvas.zoomOut() },
            ActionItem("Actual Size", enabled: open) { pane.canvas.showLifeSize() },
            ActionItem("Zoom to Fit", enabled: open && pane.canvas.isZoomed, key: "9") { pane.canvas.showAll() },
            .separator(),
        ]
        for tool in Tool.allCases {
            items.append(ActionItem(tool.title, checked: open && pane.editor?.tool == tool, enabled: open) {
                pane.canvas.endTyping(keep: true)
                pane.editor?.tool = tool
            })
        }
        items.append(.separator())
        let delete = ActionItem("Delete Capture", enabled: open, key: "\u{8}") {
            if let id = pane.editor?.shot.id { Library.shared.remove(id) }
        }
        items.append(delete)
        return items
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === newMenu {
            Sidebar.newItems().forEach { menu.addItem($0) }
        } else if menu === captureMenu {
            Self.captureItems().forEach { menu.addItem($0) }
        }
    }

    private func installMainMenu() {
        let main = NSMenu()
        func add(_ menu: NSMenu) {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }

        let app = NSMenu(title: App.name)
        app.addItem(ActionItem("About \(App.name)") { AboutWindowController.shared.show() })
        app.addItem(ActionItem("Check for Updates…") { Updates.check(byHand: true) })
        app.addItem(.separator())
        app.addItem(ActionItem("Settings…", key: ",") { MainWindow.shared.show(.settings) })
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(App.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(App.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(app)

        let file = NSMenu(title: "File")
        let new = NSMenuItem(title: "New Capture", action: nil, keyEquivalent: "")
        newMenu.delegate = self
        newMenu.autoenablesItems = false
        new.submenu = newMenu
        file.addItem(new)
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        add(file)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit)

        captureMenu.delegate = self
        captureMenu.autoenablesItems = false
        add(captureMenu)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(ActionItem("\(App.name)", key: "0") { MainWindow.shared.show() })
        add(window)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }
}
