import Foundation

/// What face unlock shows in the notch.
public enum NotchPhase: Equatable, Sendable {
    case hidden
    /// The small resting pill on the lock screen; hovering it starts a scan.
    case resting
    case looking
    case comparing
    /// Recognized; waiting for a blink or a small turn.
    case awaitingLiveness
    /// Password typed, waiting for macOS to unlock.
    case unlocking
    case success
    case failure(String)
}

/// Something that shows for a few seconds and goes away by itself.
public struct IslandNotice: Sendable, Equatable {
    /// A newer notice of the same kind replaces an older one instead of waiting behind it.
    public enum Kind: String, Sendable { case battery, lowPower, device, connection, timer, update, microphone, info }
    public enum Tint: Sendable {
        case plain, green, yellow, orange, red
        /// The one rule for every battery: green from 60%, yellow above 20%, red from there down.
        public static func battery(_ percentage: Int) -> Tint { percentage >= 60 ? .green : percentage > 20 ? .yellow : .red }
    }

    /// Headphones that can show up in 3D.
    public enum Model: String, Sendable, CaseIterable {
        case airPods, airPodsPro, airPodsMax, beatsStudio
        /// From the name of an audio device and the symbol that goes with it.
        public init?(name: String, symbol: String) {
            let name = name.lowercased()
            switch symbol {
            case "airpods": self = .airPods
            case "airpodspro": self = .airPodsPro
            case "airpodsmax": self = .airPodsMax
            // Not the Studio Buds, which look nothing like them.
            case "beats.headphones" where (name.contains("studio") || name.contains("solo")) && !name.contains("buds"): self = .beatsStudio
            default: return nil
            }
        }
    }

    public var kind: Kind
    public var model: Model?
    public var title: String
    public var detail: String?
    public var symbol: String
    public var tint: Tint

    public init(kind: Kind, model: Model? = nil, title: String, detail: String? = nil, symbol: String, tint: Tint = .plain) {
        self.model = model
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tint = tint
    }
}

/// What the opened island can show, from left to right. The player is there only while
/// something has media.
public enum IslandPage: String, Codable, CaseIterable, Sendable { case overview, nowPlaying, controls, timer }

/// What can join the music beside the closed notch.
public struct IslandExtras: Sendable, Equatable {
    public var timer: CountdownTimer?
    /// A reminder that nobody can hear you.
    public var isMuted: Bool
    public init(timer: CountdownTimer? = nil, isMuted: Bool = false) {
        self.timer = timer
        self.isMuted = isMuted
    }
    public var isEmpty: Bool { timer == nil && !isMuted }
}

/// The one thing the notch shows right now.
public enum IslandScene: Sendable, Equatable {
    /// No window at all.
    case hidden
    /// Just the notch, waiting for the pointer.
    case idle
    case level(LevelReading)
    case notice(IslandNotice)
    /// A new song's name, under the notch for a moment.
    case peek(MediaGlance, IslandExtras = IslandExtras())
    /// Cover and waveform on either side of the notch. A running timer takes the waveform's place.
    case media(MediaGlance, IslandExtras = IslandExtras())
    /// No music, but something else worth a place beside the notch.
    case status(IslandExtras)
    case page(IslandPage)
    /// Face unlock. Always wins.
    case scan(NotchPhase)
}

/// Decides who gets the notch, so features never fight over it.
///
/// Order: face unlock, then nothing at all while something else owns the notch or the
/// Mac is locked, then a level being changed, a timer that went off, a notice, the opened
/// island, a new song, what is playing or counting down, and last the plain notch. Anything with an end time reports it through `nextChange`, so the
/// app can sleep until then instead of checking.
public struct IslandArbiter: Sendable {
    /// Is the Dynamic Island part turned on? Face unlock works either way.
    public var isEnabled = false
    /// Another notch app is running, so this one stays out of the way.
    public var isSuspended = false
    public var isLocked = false
    public var scan = NotchPhase.hidden { didSet { if scan != .hidden { openPage = nil } } }

    public private(set) var openPage: IslandPage?
    /// Where opening starts without music: the page that was used last.
    public private(set) var lastPage = IslandPage.overview
    /// The countdown, if there is one. Once it has ended it stays until someone reacts.
    public var timer: CountdownTimer?
    public var showsTimerPage = true
    /// The reminder is wanted and the microphone is off. `isMicrophoneInUse`: an app listens to it, as during a call.
    public var showsMuted = false, isMicrophoneInUse = false
    /// Opened with a key, so it shows over a full-screen app too.
    public var isSummoned = false
    private var extras: IslandExtras { IslandExtras(timer: timer, isMuted: showsMuted) }
    /// What the media sources have, if anything.
    public private(set) var media: MediaStatus?
    private var peek: (glance: MediaGlance, until: TimeInterval)?
    /// When what is playing leaves the closed notch.
    private var mediaUntil: TimeInterval?
    private var level: (reading: LevelReading, until: TimeInterval)?
    private var current: (notice: IslandNotice, until: TimeInterval)?
    private var waiting: [(notice: IslandNotice, duration: TimeInterval)] = []
    /// Nothing that waited longer than a few others is news any more.
    private static let queueLimit = 4

    public init() {}

    private var isBlocked: Bool { !isEnabled || isSuspended || isLocked }
    public var hasNotice: Bool { level != nil || current != nil || peek != nil }

    /// `isTucked`: a full-screen app has the display. Levels and notices still show there.
    public func scene(at now: TimeInterval, isTucked: Bool = false) -> IslandScene {
        if scan != .hidden { return .scan(scan) }
        if isBlocked { return .hidden }
        // The controls page has sliders that move by themselves.
        if let level, level.until > now, openPage != .controls { return .level(level.reading) }
        // Once its page is open, that says it.
        if let timer, timer.isFinished, openPage != .timer {
            return .notice(IslandNotice(kind: .timer, title: "Time\u{2019}s Up", detail: CountdownTimer.name(timer.length), symbol: "timer", tint: .orange))
        }
        if let current, current.until > now { return .notice(current.notice) }
        // A call in full screen is where being muted matters most.
        if isTucked, !(showsMuted && isMicrophoneInUse), !(isSummoned && openPage != nil) { return .hidden }
        if let openPage { return .page(openPage) }
        if isTucked { return .status(IslandExtras(isMuted: true)) }
        if let peek, peek.until > now { return .peek(peek.glance, extras) }
        if let media, media.showsBesideNotch, mediaUntil.map({ $0 > now }) ?? true { return .media(media.glance, extras) }
        return extras.isEmpty ? .idle : .status(extras)
    }

    public var nextChange: TimeInterval? { [level?.until, current?.until, peek?.until, mediaUntil].compactMap { $0 }.min() }

    /// Call when `nextChange` has come.
    public mutating func advance(to now: TimeInterval) {
        if let level, level.until <= now { self.level = nil }
        if let peek, peek.until <= now { self.peek = nil }
        if let mediaUntil, mediaUntil <= now, media?.glance.isPlaying == false {
            self.mediaUntil = nil
            media?.showsBesideNotch = false
        }
        if let current, current.until <= now {
            self.current = nil
            if !waiting.isEmpty {
                let next = waiting.removeFirst()
                self.current = (next.notice, now + next.duration)
            }
        }
    }

    public mutating func show(_ reading: LevelReading, for duration: TimeInterval, at now: TimeInterval) {
        guard !isBlocked else { return }
        level = (reading, now + duration)
    }

    public mutating func post(_ notice: IslandNotice, for duration: TimeInterval, at now: TimeInterval) {
        guard !isBlocked else { return }
        if current == nil || current?.notice.kind == notice.kind || (current?.until ?? 0) <= now {
            current = (notice, now + duration)
        } else if let i = waiting.firstIndex(where: { $0.notice.kind == notice.kind }) {
            waiting[i] = (notice, duration)
        } else if waiting.count < Self.queueLimit {
            waiting.append((notice, duration))
        }
    }

    public mutating func dismissNotice(at now: TimeInterval) {
        if level == nil, current == nil {
            // Swiped away: it comes back with the next song or after a pause.
            peek = nil
            media?.showsBesideNotch = false
            mediaUntil = nil
            return
        }
        level = nil
        current?.until = now
        advance(to: now)
    }

    // MARK: Media

    /// `lingers`: how long a paused song stays beside the notch. `peeks`: how long a new one shows its name.
    public mutating func update(media glance: MediaGlance?, opensFirst: Bool, showsBesideNotch: Bool, lingers: TimeInterval, peeks: TimeInterval?, at now: TimeInterval) {
        let old = media
        guard let glance else {
            media = nil
            mediaUntil = nil
            peek = nil
            if openPage == .nowPlaying { openPage = .overview }
            return
        }
        let isNewSong = old?.glance.song != glance.song, started = glance.isPlaying && old?.glance.isPlaying != true
        var shows = showsBesideNotch && (old?.showsBesideNotch ?? false)
        if glance.isPlaying {
            if started || isNewSong { shows = showsBesideNotch }
            mediaUntil = nil
        } else if old?.glance.isPlaying == true {
            mediaUntil = now + lingers
        } else if old == nil { shows = false }
        media = MediaStatus(glance: glance, opensFirst: opensFirst, showsBesideNotch: shows)
        if let peeks, isNewSong, glance.isPlaying, !isBlocked, openPage == nil {
            peek = (glance, now + peeks)
        } else if peek != nil {
            // A later cover or a pause mustn't leave the old one showing.
            if isNewSong || !glance.isPlaying { peek = nil } else { peek?.glance = glance }
        }
    }

    public var pages: [IslandPage] {
        IslandPage.allCases.filter {
            switch $0 {
            case .nowPlaying: media != nil
            case .timer: showsTimerPage || timer != nil
            case .overview, .controls: true
            }
        }
    }

    // MARK: Opening

    public mutating func open() {
        guard !isBlocked, scan == .hidden else { return }
        openPage = timer?.isFinished == true ? .timer : media?.opensFirst == true ? .nowPlaying : timer != nil ? .timer : showsMuted ? .controls : pages.contains(lastPage) ? lastPage : .overview
        // What was asked for comes before what happened to be showing.
        level = nil
    }

    public mutating func close() {
        openPage = nil
        isSummoned = false
    }

    /// Says whether there was a page to turn to. The row of pages has two ends.
    @discardableResult
    public mutating func turnPage(by step: Int) -> Bool {
        let pages = pages
        guard let openPage, let i = pages.firstIndex(of: openPage), pages.indices.contains(i + step) else { return false }
        self.openPage = pages[i + step]
        lastPage = pages[i + step]
        return true
    }

    public mutating func turn(to page: IslandPage) {
        guard openPage != nil, pages.contains(page) else { return }
        openPage = page
        lastPage = page
    }

    /// Locking, suspending or turning it off drops everything that was showing.
    public mutating func clear() {
        openPage = nil
        level = nil
        current = nil
        waiting = []
        peek = nil
    }
}

/// Reads notices out of battery changes.
public struct BatteryWatch: Sendable {
    public struct State: Sendable, Equatable {
        public var percentage: Int
        public var isPluggedIn: Bool
        public var isCharging: Bool
        /// Until empty, or until full while charging. macOS needs a while to work it out.
        public var minutesLeft: Int?
        public init(percentage: Int, isPluggedIn: Bool, isCharging: Bool, minutesLeft: Int? = nil) {
            self.percentage = percentage
            self.isPluggedIn = isPluggedIn
            self.isCharging = isCharging
            self.minutesLeft = minutesLeft
        }

        /// "5 hr 12 min left", or nothing when there is nothing to say.
        public var timeLeft: String? {
            guard let minutesLeft, minutesLeft > 0, isCharging || !isPluggedIn else { return nil }
            let hours = minutesLeft / 60, minutes = minutesLeft % 60
            let time = [hours > 0 ? "\(hours) hr" : nil, minutes > 0 ? "\(minutes) min" : nil].compactMap { $0 }.joined(separator: " ")
            return isCharging ? "Full in \(time)" : "\(time) left"
        }
    }

    public private(set) var state: State?
    private var hasWarned = false

    public init() {}

    /// Nothing for the first reading: starting the app isn't news.
    public mutating func update(_ new: State, threshold: Int) -> IslandNotice? {
        defer { state = new }
        if new.isPluggedIn || new.percentage > threshold + 2 { hasWarned = false }
        guard let old = state else {
            hasWarned = !new.isPluggedIn && new.percentage <= threshold
            return nil
        }
        let level = "\(new.percentage)%"
        if new.isPluggedIn != old.isPluggedIn {
            return new.isPluggedIn
                ? IslandNotice(kind: .battery, title: "Charging", detail: level, symbol: "battery.100percent.bolt", tint: .battery(new.percentage))
                : IslandNotice(kind: .battery, title: "On Battery", detail: level, symbol: Self.symbol(new.percentage), tint: new.percentage <= threshold ? .red : .battery(new.percentage))
        }
        if !new.isPluggedIn, new.percentage <= threshold, !hasWarned {
            hasWarned = true
            return IslandNotice(kind: .battery, title: "Low Battery", detail: level, symbol: Self.symbol(new.percentage), tint: .red)
        }
        if new.isPluggedIn, new.percentage >= 100, old.percentage < 100 {
            return IslandNotice(kind: .battery, title: "Charged", detail: level, symbol: "battery.100percent", tint: .green)
        }
        return nil
    }

    public static func symbol(_ percentage: Int) -> String {
        switch percentage {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}
