import AppKit
import Carbon.HIToolbox
import GlanceCore

/// Glance's key combinations, which work in every app.
///
/// macOS tells Glance only when one of them is pressed. It sees no other key and needs
/// no permission for this. A combination that macOS itself uses is left to it, and so are
/// all that VoiceOver needs while it runs. On the lock screen there are none.
final class Hotkeys {
    var onPress: ((ShortcutAction) -> Void)?
    private var registered: [EventHotKeyRef] = []
    /// How many are active now.
    var count: Int { registered.count }
    private var actions: [UInt32: ShortcutAction] = [:]
    private var handler: EventHandlerRef?
    private var shortcuts = Shortcuts(), isWanted = false
    private var voiceOver: NSKeyValueObservation?
    /// While a new one is being typed in Settings.
    var isPaused = false { didSet { if isPaused != oldValue { register() } } }

    init() {
        voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.register() } } }
    }

    func update(_ shortcuts: Shortcuts, isWanted: Bool) {
        guard shortcuts != self.shortcuts || isWanted != self.isWanted else { return }
        (self.shortcuts, self.isWanted) = (shortcuts, isWanted)
        register()
    }

    private func register() {
        for key in registered { UnregisterEventHotKey(key) }
        (registered, actions) = ([], [:])
        guard isWanted, shortcuts.isOn, !isPaused else { return }
        listen()
        let system = Self.system()
        for (i, action) in ShortcutAction.allCases.enumerated() {
            guard let key = shortcuts[action], key.problem(system: system, others: []) == nil, !(key.belongsToVoiceOver && NSWorkspace.shared.isVoiceOverEnabled) else { continue }
            let id = UInt32(i + 1)
            var made: EventHotKeyRef?
            guard RegisterEventHotKey(UInt32(key.keyCode), Self.carbon(key.modifiers), EventHotKeyID(signature: 0x476C_616E, id: id), GetEventDispatcherTarget(), 0, &made) == noErr, let made else { continue }
            registered.append(made)
            actions[id] = action
        }
    }

    private func listen() {
        guard handler == nil else { return }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let event, let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue(), number = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { if let action = hotkeys.actions[number] { hotkeys.onPress?(action) } } }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    // MARK: Names and numbers

    private static let flags: [(KeyModifiers, Int, NSEvent.ModifierFlags)] = [(.control, controlKey, .control), (.option, optionKey, .option), (.shift, shiftKey, .shift), (.command, cmdKey, .command)]

    private static func carbon(_ modifiers: KeyModifiers) -> UInt32 { UInt32(flags.filter { modifiers.contains($0.0) }.reduce(0) { $0 | $1.1 }) }

    static func modifiers(of flags: NSEvent.ModifierFlags) -> KeyModifiers { Self.flags.filter { flags.contains($0.2) }.reduce(into: []) { $0.insert($1.0) } }

    /// What macOS has now, as set in System Settings under Keyboard.
    static func system() -> Set<KeyShortcut> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(all.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true, let code = entry[kHISymbolicHotKeyCode as String] as? Int, let mask = entry[kHISymbolicHotKeyModifiers as String] as? Int, (0..<0xFFFF).contains(code) else { return nil }
            return KeyShortcut(keyCode: UInt16(code), modifiers: flags.filter { mask & $0.1 != 0 }.reduce(into: []) { $0.insert($1.0) })
        })
    }

    static func name(of shortcut: KeyShortcut) -> String { shortcut.signs + key(shortcut.keyCode) }

    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "\u{21A9}", kVK_Tab: "\u{21E5}", kVK_Delete: "\u{232B}", kVK_ForwardDelete: "\u{2326}", kVK_LeftArrow: "\u{2190}", kVK_RightArrow: "\u{2192}", kVK_UpArrow: "\u{2191}",
        kVK_DownArrow: "\u{2193}", kVK_Home: "\u{2196}", kVK_End: "\u{2198}", kVK_PageUp: "\u{21DE}", kVK_PageDown: "\u{21DF}", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    /// The letter on the key in the current keyboard layout.
    private static func key(_ code: UInt16) -> String {
        if let name = named[Int(code)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, letters = [UniChar](repeating: 0, count: 4)
        let error = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress.map { UCKeyTranslate($0, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &letters) } ?? OSStatus(paramErr)
        }
        return error == noErr && length > 0 ? String(utf16CodeUnits: letters, count: length).uppercased() : "?"
    }
}
