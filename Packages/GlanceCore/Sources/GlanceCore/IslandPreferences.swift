import Foundation

/// Settings of the Dynamic Island part. Off until the user turns it on, because it
/// takes over the volume and brightness keys.
public struct IslandPreferences: Codable, Sendable, Equatable {
    public enum Displays: String, Codable, CaseIterable, Sendable {
        case builtIn, main, all
        public var title: String {
            switch self {
            case .builtIn: "Built-in display"
            case .main: "Main display"
            case .all: "All displays"
            }
        }
    }

    public enum Speed: String, Codable, CaseIterable, Sendable {
        case smooth, fast, instant
        public var title: String { rawValue.capitalized }
    }

    public enum BarStyle: String, Codable, CaseIterable, Sendable {
        case white, accent, glow, decibel
        public var title: String { rawValue.capitalized }
        public static func choices(for kind: LevelKind) -> [BarStyle] { kind == .sound ? [.white, .accent, .decibel] : [.white, .accent, .glow] }
    }

    /// One level display: sound, display brightness or keyboard light.
    public struct Level: Codable, Sendable, Equatable {
        public static let durationRange = 0.5...3.0
        public var isOn = true
        public var duration = 1.5
        public var style = BarStyle.white
        public var showsPercentage = false
        public var hidesLabel = false
        public var speed = Speed.smooth
        public init() {}
        public init(from decoder: any Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            c.read(.isOn, &isOn)
            c.read(.duration, &duration, in: Self.durationRange)
            c.read(.style, &style)
            c.read(.showsPercentage, &showsPercentage)
            c.read(.hidesLabel, &hidesLabel)
            c.read(.speed, &speed)
        }
    }

    public struct Battery: Codable, Sendable, Equatable {
        public static let durationRange = 1.0...8.0, thresholdRange = 5...50
        public var isOn = true
        public var duration = 5.0
        public var showsLowPowerMode = true
        public var warnsWhenLow = true
        public var threshold = 20
        public var playsSound = false
        /// On the date page: headphones, mouse, keyboard and the like.
        public var showsDevices = true
        /// An iPhone or cellular iPad nearby.
        public var showsPhones = true
        public var warnsForDevices = true
        /// AirPods, headphones and speakers that connect over Bluetooth.
        public var announcesConnections = true
        /// Headphones that Glance has a 3D model of.
        public var showsModels = true
        public init() {}
        public init(from decoder: any Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            c.read(.isOn, &isOn)
            c.read(.duration, &duration, in: Self.durationRange)
            c.read(.showsLowPowerMode, &showsLowPowerMode)
            c.read(.warnsWhenLow, &warnsWhenLow)
            c.read(.threshold, &threshold, in: Self.thresholdRange)
            c.read(.playsSound, &playsSound)
            c.read(.showsDevices, &showsDevices)
            c.read(.showsPhones, &showsPhones)
            c.read(.warnsForDevices, &warnsForDevices)
            c.read(.announcesConnections, &announcesConnections)
            c.read(.showsModels, &showsModels)
        }
    }

    public struct Media: Codable, Sendable, Equatable {
        public static let lingerRange = 0.0...30.0, peekRange = 1.0...6.0, heightRange = 0.35...0.8, idleRange = 30.0...1800.0
        public enum Wave: String, Codable, CaseIterable, Sendable {
            case cover, white
            public var title: String { self == .cover ? "Cover colors" : "White" }
        }
        public var isOn = true
        /// The app to come back to when nothing else plays.
        public var defaultSource: String?
        public var showsBesideNotch = true
        public var lingers = 3.0
        public var peeks = true
        public var peekDuration = 2.5
        public var wave = Wave.cover
        public var leftButton = PlayerOption.shuffle
        /// The progress bar.
        public var bar = Wave.white
        /// The full-screen player as a screen saver, while music plays and nobody touches the Mac.
        public var opensWhenIdle = false
        /// Seconds without input before it opens.
        public var idleTime = 180.0
        public static let idleChoices: [TimeInterval] = [30, 60, 120, 180, 300, 600, 900, 1800]
        /// Without this, the display goes dark when it always does.
        public var keepsDisplayOn = false
        public var showsOnLockScreen = true
        private enum Before: String, CodingKey { case idleMinutes }
        /// Where the lock screen's player is, from the top (0) to the bottom (1).
        public var lockScreenHeight = 0.68
        public init() {}
        public init(from decoder: any Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            c.read(.isOn, &isOn)
            defaultSource = (try? c.decodeIfPresent(String.self, forKey: .defaultSource)) ?? nil
            c.read(.showsBesideNotch, &showsBesideNotch)
            c.read(.lingers, &lingers, in: Self.lingerRange)
            c.read(.peeks, &peeks)
            c.read(.peekDuration, &peekDuration, in: Self.peekRange)
            c.read(.wave, &wave)
            c.read(.bar, &bar)
            c.read(.leftButton, &leftButton)
            c.read(.opensWhenIdle, &opensWhenIdle)
            c.read(.idleTime, &idleTime, in: Self.idleRange)
            // 1.5 and 1.6.0 counted whole minutes.
            if !c.contains(.idleTime), let minutes = (try? decoder.container(keyedBy: Before.self).decodeIfPresent(Int.self, forKey: .idleMinutes)) ?? nil {
                idleTime = min(max(Double(minutes) * 60, Self.idleRange.lowerBound), Self.idleRange.upperBound)
            }
            c.read(.keepsDisplayOn, &keepsDisplayOn)
            c.read(.showsOnLockScreen, &showsOnLockScreen)
            c.read(.lockScreenHeight, &lockScreenHeight, in: Self.heightRange)
        }
    }

    public static let adjustmentRange = -20.0...20.0, hoverRange = 0.0...1.0

    public var isOn = false
    public var displays = Displays.main
    public var hidesInFullScreen = true
    public var hidesInMissionControl = true
    public var hidesFromCapture = false
    public var simulatesNotch = false
    public var opensOnHover = true
    public var hoverDelay = 0.0
    public var swipeOpens = true
    /// Sideways with three fingers, or with two on pages without a song.
    public var swipeCycles = true
    public var swipeDismisses = true
    /// Sideways with two fingers, on the player and on the closed notch while something plays.
    public var swipeSkips = true
    public var naturalSwipes = false
    public var showsOutline = false
    public var widthAdjustment = 0.0
    public var heightAdjustment = 0.0
    public var overshoots = true
    public var showsOutputDevice = true
    public var showsTimerPage = true
    public var focusPlan = FocusPlan()
    public var showsFocusTimer = false
    public var showsMutedMicrophone = true
    public var shortcuts = Shortcuts()
    public var sound = Level()
    public var display = Level()
    public var keyboard = Level()
    public var battery = Battery()
    public var media = Media()

    public init() {}

    public init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        c.read(.isOn, &isOn)
        c.read(.displays, &displays)
        c.read(.hidesInFullScreen, &hidesInFullScreen)
        c.read(.hidesInMissionControl, &hidesInMissionControl)
        c.read(.hidesFromCapture, &hidesFromCapture)
        c.read(.simulatesNotch, &simulatesNotch)
        c.read(.opensOnHover, &opensOnHover)
        c.read(.hoverDelay, &hoverDelay, in: Self.hoverRange)
        c.read(.swipeOpens, &swipeOpens)
        c.read(.swipeCycles, &swipeCycles)
        c.read(.swipeDismisses, &swipeDismisses)
        c.read(.swipeSkips, &swipeSkips)
        c.read(.naturalSwipes, &naturalSwipes)
        c.read(.showsOutline, &showsOutline)
        c.read(.widthAdjustment, &widthAdjustment, in: Self.adjustmentRange)
        c.read(.heightAdjustment, &heightAdjustment, in: Self.adjustmentRange)
        c.read(.overshoots, &overshoots)
        c.read(.showsOutputDevice, &showsOutputDevice)
        c.read(.showsTimerPage, &showsTimerPage)
        c.read(.focusPlan, &focusPlan)
        c.read(.showsFocusTimer, &showsFocusTimer)
        c.read(.showsMutedMicrophone, &showsMutedMicrophone)
        c.read(.shortcuts, &shortcuts)
        c.read(.sound, &sound)
        c.read(.display, &display)
        c.read(.keyboard, &keyboard)
        c.read(.battery, &battery)
        c.read(.media, &media)
    }

    public subscript(kind: LevelKind) -> Level {
        get { switch kind { case .sound: sound; case .display: display; case .keyboard: keyboard } }
        set { switch kind { case .sound: sound = newValue; case .display: display = newValue; case .keyboard: keyboard = newValue } }
    }

    public var swipeRules: SwipeTracker.Rules {
        SwipeTracker.Rules(opens: swipeOpens, cycles: swipeCycles, dismisses: swipeDismisses, skips: swipeSkips, isNatural: naturalSwipes)
    }
}

extension KeyedDecodingContainer {
    /// Leaves the default in place when a value is missing or malformed, so one bad
    /// field never costs the others.
    fileprivate func read<T: Decodable>(_ key: Key, _ value: inout T) {
        if let stored = (try? decodeIfPresent(T.self, forKey: key)) ?? nil { value = stored }
    }

    fileprivate func read<T: Decodable & Comparable>(_ key: Key, _ value: inout T, in range: ClosedRange<T>) {
        read(key, &value)
        value = min(max(value, range.lowerBound), range.upperBound)
    }
}
