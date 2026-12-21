import Foundation

/// A key combination that works in every app.
///
/// It would win over the same combination in the app in front. So only those are allowed
/// that apps and macOS hardly use: Control and Command together with Option or Shift.
/// What macOS itself has on its list is refused as well.
public struct KeyShortcut: Codable, Sendable, Equatable, Hashable {
    public var keyCode: UInt16
    public var modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public enum Problem: Sendable, Equatable {
        case tooCommon, usedByMac, usedByGlance
        public var message: String {
            switch self {
            case .tooCommon: "Hold Control and Command, and also Option or Shift. Apps hardly use those."
            case .usedByMac: "macOS uses this one already."
            case .usedByGlance: "Glance uses this one already."
            }
        }
    }

    /// `system`: what macOS has. `others`: Glance's own remaining ones.
    public func problem(system: Set<KeyShortcut>, others: [KeyShortcut]) -> Problem? {
        guard modifiers.contains(.control), modifiers.contains(.command), modifiers.contains(.option) || modifiers.contains(.shift) else { return .tooCommon }
        return system.contains(self) ? .usedByMac : others.contains(self) ? .usedByGlance : nil
    }

    /// VoiceOver takes everything with Control and Option for itself.
    public var belongsToVoiceOver: Bool { modifiers.contains(.control) && modifiers.contains(.option) }

    /// The signs, in the order macOS shows them.
    public var signs: String {
        [(KeyModifiers.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"), (.command, "\u{2318}")].filter { modifiers.contains($0.0) }.map(\.1).joined()
    }
}

public enum ShortcutAction: String, Codable, CaseIterable, Sendable {
    case openNotch, fullScreen, muteMicrophone
    public var title: String {
        switch self {
        case .openNotch: "Open and close the notch"
        case .fullScreen: "Full-screen player"
        case .muteMicrophone: "Mute the microphone"
        }
    }
}

/// Which combinations are on. One that was removed stays removed.
public struct Shortcuts: Codable, Sendable, Equatable {
    public var isOn = true
    private var keys: [String: KeyShortcut]
    private static let usual: KeyModifiers = [.control, .option, .command]
    /// N, F and M.
    public static let standard: [ShortcutAction: KeyShortcut] = [
        .openNotch: KeyShortcut(keyCode: 45, modifiers: usual), .fullScreen: KeyShortcut(keyCode: 3, modifiers: usual), .muteMicrophone: KeyShortcut(keyCode: 46, modifiers: usual),
    ]

    public init() { keys = Dictionary(uniqueKeysWithValues: Self.standard.map { ($0.key.rawValue, $0.value) }) }

    public init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let on = (try? c.decodeIfPresent(Bool.self, forKey: .isOn)) ?? nil { isOn = on }
        // Never one that a hand edit made dangerous, such as Command-Q.
        if let stored = (try? c.decodeIfPresent([String: KeyShortcut].self, forKey: .keys)) ?? nil { keys = stored.filter { $0.value.problem(system: [], others: []) == nil } }
    }

    public subscript(action: ShortcutAction) -> KeyShortcut? {
        get { keys[action.rawValue] }
        set { keys[action.rawValue] = newValue }
    }
}

/// When the full-screen player may open as a screen saver.
public enum SaverRule {
    /// Until the next look. The Mac doesn't say when someone touched it, but how long ago.
    public static func wait(idle: TimeInterval, after limit: TimeInterval) -> TimeInterval { max(limit - idle, 1) }

    /// `isDisplayHeld`: another app keeps the display on, as for a film, a call or a presentation.
    /// It would be in the way then. A full-screen app alone isn't: many people work in one.
    public static func mayOpen(idle: TimeInterval, after limit: TimeInterval, isPlaying: Bool, isLocked: Bool, isDisplayHeld: Bool, isBusy: Bool) -> Bool {
        isPlaying && idle >= limit && !isLocked && !isDisplayHeld && !isBusy
    }
}
