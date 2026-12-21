import Foundation

/// The keys Glance answers with its own display in the notch.
public enum MediaKey: Int, Sendable, CaseIterable {
    // Numbers from IOKit's ev_keymap.h.
    case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    case keyboardUp = 21, keyboardDown = 22, keyboardToggle = 23

    public var level: LevelKind {
        switch self {
        case .volumeUp, .volumeDown, .mute: .sound
        case .brightnessUp, .brightnessDown: .display
        case .keyboardUp, .keyboardDown, .keyboardToggle: .keyboard
        }
    }

    /// +1, -1, or 0 for keys that toggle.
    public var direction: Int {
        switch self {
        case .volumeUp, .brightnessUp, .keyboardUp: 1
        case .volumeDown, .brightnessDown, .keyboardDown: -1
        case .mute, .keyboardToggle: 0
        }
    }
}

public enum LevelKind: String, Codable, Sendable, CaseIterable { case sound, display, keyboard }

/// One media key event, taken apart. The packing is the one macOS has used since NeXT:
/// key number in the high half, then up or down, then a repeat flag.
public struct MediaKeyPress: Sendable, Equatable {
    public var key: MediaKey
    public var isDown: Bool
    public var isRepeat: Bool

    /// `nil` for play, skip, eject and everything else that isn't ours to handle.
    public init?(subtype: Int, data1: Int) {
        guard subtype == 8, let key = MediaKey(rawValue: (data1 & 0xFFFF_0000) >> 16) else { return nil }
        self.key = key
        isDown = (data1 & 0xFF00) >> 8 == 0x0A
        isRepeat = data1 & 1 == 1
    }
}

public struct KeyModifiers: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = KeyModifiers(rawValue: 1), option = KeyModifiers(rawValue: 2)
    public static let command = KeyModifiers(rawValue: 4), control = KeyModifiers(rawValue: 8)
}

/// How a level from 0 to 1 moves when a key is pressed.
public enum LevelStep {
    public static let full = 1.0 / 16, fine = 1.0 / 64

    /// Option opens the matching page of System Settings and Command belongs to other
    /// apps, so those presses go on to macOS. Shift and Option together mean small steps.
    public static func isOurs(_ modifiers: KeyModifiers) -> Bool {
        modifiers.isDisjoint(with: [.command, .control]) && modifiers.contains(.option) == modifiers.contains(.shift)
            || modifiers == .shift
    }

    public static func size(_ modifiers: KeyModifiers) -> Double { modifiers.isSuperset(of: [.shift, .option]) ? fine : full }

    /// Moves to the next mark on the scale, as macOS does, so that a level set with a
    /// slider snaps into line. Also says whether the press ran into an end.
    public static func move(_ level: Double, direction: Int, step: Double) -> (level: Double, hitEnd: Bool) {
        let level = min(max(level, 0), 1), marks = level / step
        // The small allowance keeps a level that is on a mark, give or take rounding, from staying there.
        let next = direction > 0 ? (marks + 0.01).rounded(.down) + 1 : (marks - 0.01).rounded(.up) - 1
        let new = min(max(next * step, 0), 1)
        return (new, direction > 0 ? level > 0.999 : level < 0.001)
    }
}

/// How far the island stretches when a key is pressed at the end of the scale.
/// Like a rubber band: each further press adds less.
public struct Overshoot: Sendable, Equatable {
    public static let limit = 22.0
    private var presses = 0
    private var direction = 0
    private var lastAt = -Double.infinity

    public init() {}

    /// Points to stretch by, signed by direction, for a press at an end at `time`.
    public mutating func press(direction: Int, at time: TimeInterval) -> Double {
        if direction != self.direction || time - lastAt > 0.35 { presses = 0 }
        self.direction = direction
        lastAt = time
        presses += 1
        // Sums to the limit however long the key is held.
        return Double(direction) * Self.limit * 0.45 * pow(0.55, Double(presses - 1))
    }
}

/// What the level display shows.
public struct LevelReading: Sendable, Equatable {
    public var kind: LevelKind
    public var value: Double
    public var isMuted: Bool
    /// The output's SF Symbol and name, for sound.
    public var symbol: String?
    public var name: String?

    public init(kind: LevelKind, value: Double, isMuted: Bool = false, symbol: String? = nil, name: String? = nil) {
        self.kind = kind
        self.value = min(max(value, 0), 1)
        self.isMuted = isMuted
        self.symbol = symbol
        self.name = name
    }

    public var shown: Double { isMuted ? 0 : value }
    public var percentage: Int { Int((shown * 100).rounded()) }

    /// For the decibel style: green for ordinary levels, orange and red for loud ones.
    /// Returns a hue between 0 (red) and 1/3 (green).
    public static func decibelHue(_ value: Double) -> Double {
        let start = 0.55, v = min(max(value, 0), 1)
        return v <= start ? 0.38 : max(0, 0.38 * (1 - (v - start) / (1 - start)))
    }
}

/// Picks a picture for a sound output from what CoreAudio says about it.
public enum OutputSymbol {
    public enum Transport: Sendable { case builtIn, bluetooth, display, airPlay, usb, other }

    public static func name(for device: String, transport: Transport, isHeadphoneJack: Bool = false) -> String {
        let name = device.lowercased()
        if name.contains("airpods") {
            if name.contains("max") { return "airpodsmax" }
            return name.contains("pro") ? "airpodspro" : "airpods"
        }
        if name.contains("beats") || name.contains("powerbeats") { return "beats.headphones" }
        if name.contains("homepod") { return name.contains("mini") ? "homepodmini.fill" : "homepod.fill" }
        if isHeadphoneJack || name.contains("headphone") || name.contains("headset") || name.contains("buds") { return "headphones" }
        switch transport {
        case .builtIn: return "laptopcomputer"
        case .bluetooth: return "headphones"
        case .display: return "display"
        case .airPlay: return "hifispeaker.fill"
        case .usb, .other: return "hifispeaker.fill"
        }
    }
}
