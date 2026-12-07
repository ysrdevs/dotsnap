import AppKit
import Carbon.HIToolbox

/// The three ways to capture.
enum CaptureMode: String, CaseIterable, Codable {
    case area, window, screen

    var title: String {
        switch self {
        case .area: return "Capture Area"
        case .window: return "Capture Window"
        case .screen: return "Capture Whole Screen"
        }
    }

    /// The short name, for a row of settings.
    var short: String {
        switch self {
        case .area: return "Area"
        case .window: return "Window"
        case .screen: return "Whole screen"
        }
    }

    var symbol: String {
        switch self {
        case .area: return "rectangle.dashed"
        case .window: return "macwindow"
        case .screen: return "display"
        }
    }

    /// Shift and Command with 1 and 2, beside macOS's own 3, 4 and 5. A window is the area's key with Option.
    var defaultShortcut: Shortcut {
        switch self {
        case .screen: return Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: [.shift, .command])
        case .area: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: [.shift, .command])
        case .window: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: [.option, .shift, .command])
        }
    }
}

/// A key with the modifier keys held with it.
struct Shortcut: Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: NSEvent.ModifierFlags

    static let allowed: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.allowed)
    }

    static func == (a: Shortcut, b: Shortcut) -> Bool {
        a.keyCode == b.keyCode && a.modifiers.rawValue == b.modifiers.rawValue
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers.rawValue)
    }

    /// As it is kept in the settings: "key:modifiers". Anything else, an empty text included, is no shortcut.
    init?(saved: String) {
        let parts = saved.split(separator: ":").compactMap { UInt($0) }
        guard parts.count == 2, let key = UInt32(exactly: parts[0]) else { return nil }
        self.init(keyCode: key, modifiers: NSEvent.ModifierFlags(rawValue: parts[1]))
    }

    var saved: String { "\(keyCode):\(modifiers.rawValue)" }

    /// A shortcut that works everywhere needs Command, Control or Option: a bare key, or one with only Shift,
    /// is something people type.
    var isUsable: Bool {
        !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    /// The modifier keys the way Carbon counts them.
    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.option) { result |= UInt32(optionKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    /// The modifier keys as their signs, in the order macOS writes them.
    var modifierWords: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text
    }

    /// The whole shortcut as macOS writes it: ⇧⌘2.
    var words: String { modifierWords + Self.keyName(keyCode) }

    /// The key alone, for a menu item's key equivalent, or nil for a key a menu cannot show.
    var menuKey: String? {
        let name = Self.keyName(keyCode)
        return name.count == 1 ? name.lowercased() : nil
    }

    private static let names: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5",
        kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
        kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]

    /// What is printed on a key. The table is the American layout; on the real Mac the keyboard in use is asked
    /// first, so a key reads the way it does on the user's own keyboard.
    static func keyName(_ keyCode: UInt32) -> String {
        if App.scratchHome == nil, let known = names[Int(keyCode)], known.count > 1 || known == "Space" { return known }
        if App.scratchHome == nil, let typed = typedName(keyCode) { return typed }
        return names[Int(keyCode)] ?? "Key \(keyCode)"
    }

    /// The character the keyboard in use gives for a key with nothing held.
    private static func typedName(_ keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
