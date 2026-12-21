import Foundation

public enum NotchStyle: String, Codable, CaseIterable, Sendable {
    case original, minimal
    public var title: String { self == .original ? "Original" : "Minimal" }
}

/// What the island lines up with on a Mac with a notch.
public enum NotchSize: String, Codable, CaseIterable, Sendable {
    case standard, alcove
    public var title: String { self == .standard ? "Standard" : "Match Alcove" }
}

public enum AppearanceChoice: String, Codable, CaseIterable, Sendable {
    case system, light, dark
    public var title: String {
        switch self {
        case .system: "Follow System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// Everything the user can configure. No secrets live here.
public struct Preferences: Codable, Sendable, Equatable {
    public static let scanTimeoutRange: ClosedRange<Double> = 3...20
    public static let idleChoices = [15, 60, 240, 720, 1440, 4320, 0]
    public static let failureRange = 2...10
    public static let cooldownChoices = [1, 5, 15, 60]

    public var enabled = true
    public var pause = PauseState.active
    /// Scanning the instant the screen locks is off by default: if you lock the
    /// Mac and haven't walked away yet, it would unlock again immediately.
    public var triggers: Set<ScanTrigger> = [.wake, .space]
    public var scanTimeout = 8.0
    public var threshold = FaceMatcher.defaultThreshold
    public var strictness = LivenessStrictness.heavy
    /// 0 means never.
    public var idleLockMinutes = 720
    public var maxFailures = 5
    public var cooldownMinutes = 5
    public var placesEnabled = false
    public var places: [TrustedPlace] = []
    public var cameraID: String?
    /// Used when the Mac's own display is off, for example with the lid closed.
    public var externalCameraID: String?
    public var edgeLight = true
    public var edgeLightBrightness = 0.8
    public var showNotch = true
    public var notchStyle = NotchStyle.original
    public var notchSize = NotchSize.standard
    public var island = IslandPreferences()
    public var haptics = true
    public var authorizeAtLaunch = true
    public var appearance = AppearanceChoice.system
    public var checkForUpdates = false
    /// Also installs what the daily check finds.
    public var updatesAutomatically = false
    /// The question whether to update automatically is asked once.
    public var wasAskedAboutUpdates = false
    /// Survives a restart of the app.
    public var timer: CountdownTimer?
    /// Set when a typed password failed to unlock the Mac. Blocks typing until
    /// the user enters and verifies it again.
    public var passwordNeedsReentry = false
    public var acceptedDisclaimer = false
    public var onboardingComplete = false

    public init() {}

    public var idleLimit: TimeInterval? { idleLockMinutes <= 0 ? nil : TimeInterval(idleLockMinutes) * 60 }

    /// Reads each field on its own, so a value that is missing or malformed (an
    /// older version, a hand edit) falls back to its default instead of
    /// discarding every other setting. Numbers are clamped to what the UI allows.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T { min(max(value, range.lowerBound), range.upperBound) }
        let d = Preferences()
        enabled = read(.enabled, d.enabled)
        pause = read(.pause, d.pause)
        triggers = read(.triggers, d.triggers)
        scanTimeout = clamp(read(.scanTimeout, d.scanTimeout), Self.scanTimeoutRange)
        threshold = clamp(read(.threshold, d.threshold), FaceMatcher.thresholdRange)
        strictness = read(.strictness, d.strictness)
        idleLockMinutes = max(0, read(.idleLockMinutes, d.idleLockMinutes))
        maxFailures = clamp(read(.maxFailures, d.maxFailures), Self.failureRange)
        cooldownMinutes = clamp(read(.cooldownMinutes, d.cooldownMinutes), 1...1440)
        placesEnabled = read(.placesEnabled, d.placesEnabled)
        places = read(.places, d.places)
        cameraID = read(.cameraID, d.cameraID)
        externalCameraID = read(.externalCameraID, d.externalCameraID)
        edgeLight = read(.edgeLight, d.edgeLight)
        edgeLightBrightness = clamp(read(.edgeLightBrightness, d.edgeLightBrightness), 0.2...1)
        showNotch = read(.showNotch, d.showNotch)
        notchStyle = read(.notchStyle, d.notchStyle)
        notchSize = read(.notchSize, d.notchSize)
        island = read(.island, d.island)
        haptics = read(.haptics, d.haptics)
        authorizeAtLaunch = read(.authorizeAtLaunch, d.authorizeAtLaunch)
        appearance = read(.appearance, d.appearance)
        checkForUpdates = read(.checkForUpdates, d.checkForUpdates)
        updatesAutomatically = read(.updatesAutomatically, d.updatesAutomatically)
        wasAskedAboutUpdates = read(.wasAskedAboutUpdates, d.wasAskedAboutUpdates)
        timer = read(.timer, d.timer)
        passwordNeedsReentry = read(.passwordNeedsReentry, d.passwordNeedsReentry)
        acceptedDisclaimer = read(.acceptedDisclaimer, d.acceptedDisclaimer)
        onboardingComplete = read(.onboardingComplete, d.onboardingComplete)
    }
}
