import AppKit
import Carbon.HIToolbox

/// Every global action SnapBar offers. Menus, Settings and hotkeys all read
/// titles and shortcuts from here, never from hard-coded strings.
enum Action: String, CaseIterable {
    case captureArea, captureWindow, captureScreen, recordArea, recordScreen,
         copyText, pickColor, editLast, pinLast, searchCaptures

    var title: String {
        switch self {
        case .captureArea: return "Capture Area"
        case .captureWindow: return "Capture Window"
        case .captureScreen: return "Capture Screen"
        case .recordArea: return "Record Area"
        case .recordScreen: return "Record Entire Screen"
        case .copyText: return "Copy Text from Screen"
        case .pickColor: return "Pick Color from Screen"
        case .editLast: return "Edit Last Capture"
        case .pinLast: return "Pin Last Capture"
        case .searchCaptures: return "Search Captures"
        }
    }

    var symbol: String {
        switch self {
        case .captureArea: return "rectangle.dashed"
        case .captureWindow: return "macwindow"
        case .captureScreen: return "display"
        case .recordArea: return "record.circle"
        case .recordScreen: return "rectangle.inset.filled.badge.record"
        case .copyText: return "text.viewfinder"
        case .pickColor: return "eyedropper"
        case .editLast: return "pencil.tip.crop.circle"
        case .pinLast: return "pin"
        case .searchCaptures: return "magnifyingglass"
        }
    }

    /// ⌃⇧ instead of ⇧⌘ so they mirror the system's ⇧⌘3/4/5 without conflicting with them.
    var defaultShortcut: Shortcut? {
        let ctrlShift = UInt32(controlKey | shiftKey)
        let key: Int
        switch self {
        case .captureArea: key = kVK_ANSI_4
        case .captureWindow: key = kVK_ANSI_6
        case .captureScreen: key = kVK_ANSI_3
        case .recordArea: key = kVK_ANSI_5
        case .recordScreen: return Shortcut(keyCode: UInt32(kVK_ANSI_5), carbonModifiers: ctrlShift | UInt32(optionKey))
        case .copyText: key = kVK_ANSI_2
        case .pickColor: key = kVK_ANSI_C
        case .editLast: key = kVK_ANSI_E
        case .pinLast: key = kVK_ANSI_P
        case .searchCaptures: key = kVK_ANSI_H
        }
        return Shortcut(keyCode: UInt32(key), carbonModifiers: ctrlShift)
    }

    var proFeature: ProFeature? { self == .pinLast ? .pin : nil }

    /// Record actions stop a running recording instead of starting another.
    func run() {
        let services = AppServices.shared
        switch self {
        case .captureArea: services.captureArea()
        case .captureWindow: services.captureWindow()
        case .captureScreen: services.captureScreen()
        case .recordArea, .recordScreen:
            if services.capture.isRecording {
                services.stopRecording()
            } else if self == .recordArea {
                services.recordArea()
            } else {
                services.recordScreen()
            }
        case .copyText: services.copyTextFromScreen()
        case .pickColor: services.pickColor()
        case .editLast: services.editLastCapture()
        case .pinLast: services.pinLastCapture()
        case .searchCaptures: services.openHistory(focusSearch: true)
        }
    }
}

/// A global key combination: a kVK_* key code plus Carbon modifier masks.
struct Shortcut: Codable, Hashable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    /// "⌃⇧4", with the key named for the current keyboard layout.
    var displayString: String {
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        if let special = Self.specialKeys[Int(keyCode)] { return s + special.display }
        if let fIndex = Self.fKeys.firstIndex(of: Int(keyCode)) { return s + "F\(fIndex + 1)" }
        return s + (Self.layoutCharacter(for: keyCode)?.uppercased() ?? "?")
    }

    /// For NSMenuItem.keyEquivalent, so macOS draws the glyphs itself.
    var menuKeyEquivalent: String {
        if let special = Self.specialKeys[Int(keyCode)] { return special.menu }
        if let fIndex = Self.fKeys.firstIndex(of: Int(keyCode)),
           let scalar = Unicode.Scalar(UInt32(NSF1FunctionKey + fIndex)) {
            return String(Character(scalar))
        }
        return Self.layoutCharacter(for: keyCode)?.lowercased() ?? ""
    }

    var menuModifierMask: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    static let fKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    private static func functionKey(_ key: Int) -> String {
        String(Character(Unicode.Scalar(UInt32(key))!))
    }

    private static let specialKeys: [Int: (display: String, menu: String)] = [
        kVK_Return: ("↩", "\r"),
        kVK_Tab: ("⇥", "\t"),
        kVK_Space: ("Space", " "),
        kVK_Delete: ("⌫", "\u{8}"),
        kVK_ForwardDelete: ("⌦", functionKey(NSDeleteFunctionKey)),
        kVK_Escape: ("⎋", "\u{1b}"),
        kVK_LeftArrow: ("←", functionKey(NSLeftArrowFunctionKey)),
        kVK_RightArrow: ("→", functionKey(NSRightArrowFunctionKey)),
        kVK_UpArrow: ("↑", functionKey(NSUpArrowFunctionKey)),
        kVK_DownArrow: ("↓", functionKey(NSDownArrowFunctionKey)),
        kVK_Home: ("↖", functionKey(NSHomeFunctionKey)),
        kVK_End: ("↘", functionKey(NSEndFunctionKey)),
        kVK_PageUp: ("⇞", functionKey(NSPageUpFunctionKey)),
        kVK_PageDown: ("⇟", functionKey(NSPageDownFunctionKey)),
    ]

    /// The ASCII-capable layout, as the system uses for shortcuts, so a Cyrillic
    /// or Greek input source still shows ⌃⇧C rather than a non-Latin letter.
    private static func layoutCharacter(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { buf -> OSStatus in
            guard let layout = buf.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars
            )
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }
}

extension Shortcut {
    /// nil unless ⌃ or ⌘ is held, or the key is F1–F20.
    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        let isFKey = Self.fKeys.contains(Int(event.keyCode))
        // macOS 15+ RegisterEventHotKey refuses ⌥ and ⌥⇧ alone, which would read as "Used by another app".
        guard isFKey || !flags.isDisjoint(with: [.control, .command]) else { return nil }
        var mods = 0
        if flags.contains(.control) { mods |= controlKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.shift) { mods |= shiftKey }
        if flags.contains(.command) { mods |= cmdKey }
        self.init(keyCode: UInt32(event.keyCode), carbonModifiers: UInt32(mods))
    }
}

enum ShortcutConflict { case usedByAnotherApp, usedByMacOS }

/// Persists the user's shortcuts and keeps the global hotkeys registered to match.
enum ShortcutStore {
    static let didChange = Notification.Name("SnapBarShortcutsDidChange")

    private static let hotkeys = HotkeyManager()
    private static var refused: Set<Action> = []
    private static var suspended = false

    private static func storeKey(_ action: Action) -> String { "shortcut.\(action.rawValue)" }

    /// No stored value means the default; empty data means the user chose None.
    static func shortcut(for action: Action) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: storeKey(action)) else { return action.defaultShortcut }
        return data.isEmpty ? nil : try? JSONDecoder().decode(Shortcut.self, from: data)
    }

    /// nil = none. Persists, re-registers and posts didChange.
    static func set(_ shortcut: Shortcut?, for action: Action) {
        let data = shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        UserDefaults.standard.set(data, forKey: storeKey(action))
        registerAll()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func restoreDefaults() {
        Action.allCases.forEach { UserDefaults.standard.removeObject(forKey: storeKey($0)) }
        registerAll()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Best effort: RegisterEventHotKey can succeed even when another app owns the combination.
    static var conflicts: [Action: ShortcutConflict] {
        let system = macOSShortcuts()
        var result: [Action: ShortcutConflict] = [:]
        for action in Action.allCases {
            guard let shortcut = shortcut(for: action) else { continue }
            if system.contains(shortcut) {
                result[action] = .usedByMacOS
            } else if refused.contains(action) {
                result[action] = .usedByAnotherApp
            }
        }
        return result
    }

    /// While a shortcut recorder has focus, so the keys it records don't fire.
    static func suspend() {
        suspended = true
        hotkeys.unregisterAll()
    }

    static func resume() {
        suspended = false
        registerAll()
    }

    /// Registers every action's current shortcut. Called at launch and after any change.
    static func registerAll() {
        hotkeys.unregisterAll()
        guard !suspended else { return }
        refused = []
        for action in Action.allCases {
            guard let shortcut = shortcut(for: action) else { continue }
            let ok = hotkeys.register(keyCode: Int(shortcut.keyCode), modifiers: Int(shortcut.carbonModifiers)) {
                action.run()
            }
            if !ok { refused.insert(action) }
        }
    }

    /// The enabled shortcuts in System Settings › Keyboard › Keyboard Shortcuts.
    private static func macOSShortcuts() -> Set<Shortcut> {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let mask = UInt32(cmdKey | shiftKey | optionKey | controlKey)
        return Set(entries.compactMap { entry -> Shortcut? in
            guard (entry["kHISymbolicHotKeyEnabled"] as? Bool) == true,
                  let code = entry["kHISymbolicHotKeyCode"] as? Int,
                  let mods = entry["kHISymbolicHotKeyModifiers"] as? Int else { return nil }
            return Shortcut(keyCode: UInt32(code), carbonModifiers: UInt32(mods) & mask)
        })
    }
}
