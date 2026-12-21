import Foundation

/// One app that has media, as the media helper describes it.
public struct MediaSource: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var bundleID: String
    public var name: String
    public var isPlaying: Bool
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval
    /// The position at `timestamp`.
    public var elapsed: TimeInterval
    public var timestamp: TimeInterval
    public var rate: Double
    public var isExplicit: Bool
    public var isLive: Bool
    /// `nil` if the app doesn't say.
    public var shuffles: Bool?
    /// 1 off, 2 one song, 3 all.
    public var repeatMode: Int?
    public var isLiked: Bool?
    /// Names the cover. The picture comes separately.
    public var artwork: String?
    /// What the app accepts, or `nil` if it doesn't say.
    public var commands: Set<Int>?

    private enum Key: String, CodingKey {
        case id, bundleID, name, isPlaying, title, artist, album, duration, elapsed = "elapsedTime", timestamp, rate = "playbackRate", isExplicit, isLive, shuffles, repeatMode, isLiked, artwork, commands
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func read<T: Decodable>(_ key: Key, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        id = try c.decode(String.self, forKey: .id)
        bundleID = read(.bundleID, "")
        name = read(.name, "")
        isPlaying = read(.isPlaying, false)
        title = read(.title, "")
        artist = read(.artist, "")
        album = read(.album, "")
        duration = max(0, read(.duration, 0))
        elapsed = max(0, read(.elapsed, 0))
        timestamp = read(.timestamp, 0)
        rate = read(.rate, 1)
        isExplicit = read(.isExplicit, false)
        isLive = read(.isLive, false)
        shuffles = read(.shuffles, nil)
        repeatMode = read(.repeatMode, nil)
        isLiked = read(.isLiked, nil)
        artwork = read(.artwork, nil)
        commands = read(.commands, nil)
    }

    public init(
        id: String, bundleID: String, name: String = "", isPlaying: Bool = false, title: String = "", artist: String = "", album: String = "",
        duration: TimeInterval = 0, elapsed: TimeInterval = 0, timestamp: TimeInterval = 0, rate: Double = 1, artwork: String? = nil
    ) {
        (self.id, self.bundleID, self.name, self.isPlaying) = (id, bundleID, name, isPlaying)
        (self.title, self.artist, self.album, self.duration) = (title, artist, album, duration)
        (self.elapsed, self.timestamp, self.rate, self.artwork) = (elapsed, timestamp, rate, artwork)
        (isExplicit, isLive, shuffles, commands) = (false, false, nil, nil)
    }

    /// Without a name there is nothing to show, for example while a page is loading.
    public var hasContent: Bool { !title.isEmpty || !artist.isEmpty }
    public var isEndless: Bool { isLive || duration <= 0 }

    public func accepts(_ command: MediaCommand) -> Bool { commands?.contains(command.rawValue) ?? true }

    /// Apps report a position only now and then, so it is carried forward.
    public func position(at time: TimeInterval) -> TimeInterval {
        let moved = isPlaying && timestamp > 0 ? max(0, time - timestamp) * (rate > 0 ? rate : 1) : 0
        return isEndless ? elapsed + moved : min(elapsed + moved, duration)
    }

    /// 3:07, or 1:02:45.
    public static func clock(_ time: TimeInterval) -> String {
        let seconds = Int(max(0, time.isFinite ? time : 0)), s = String(format: "%02d", seconds % 60)
        return seconds < 3600 ? "\(seconds / 60):\(s)" : "\(seconds / 3600):\(String(format: "%02d", seconds / 60 % 60)):\(s)"
    }
}

/// The part of a source that the closed notch shows. Leaves out the position, so that a
/// playing song isn't a constant change.
public struct MediaGlance: Sendable, Equatable {
    public struct Song: Sendable, Equatable {
        public var source, title, artist, album: String
    }
    public var song: Song
    public var isPlaying: Bool
    public var artwork: String?

    public init(_ source: MediaSource) {
        song = Song(source: source.id, title: source.title, artist: source.artist, album: source.album)
        isPlaying = source.isPlaying
        artwork = source.artwork
    }

    public var line: String { [song.title, song.artist].filter { !$0.isEmpty }.joined(separator: " – ") }
}

public struct MediaStatus: Sendable, Equatable {
    public var glance: MediaGlance
    /// The island opens on the player, not on the page used last.
    public var opensFirst: Bool
    public var showsBesideNotch: Bool
}

/// Chooses which app's media to show when several have some.
///
/// Whatever started playing last wins, so the island follows what you do. When nothing
/// plays, it goes back to the default source if that has something, and otherwise stays
/// with what it showed last.
public struct MediaPicker: Sendable {
    /// Bundle identifier of the default source, or `nil` for automatic.
    public var defaultSource: String?
    public private(set) var sources: [MediaSource] = []
    private var startedAt: [String: TimeInterval] = [:]
    private var stoppedAt: [String: TimeInterval] = [:]
    private var lastShown: String?
    /// Picked by hand. Holds until something else starts.
    private var chosen: String?

    /// How long after a pause the island still opens on the player.
    static let freshness: TimeInterval = 300

    public init(defaultSource: String? = nil) { self.defaultSource = defaultSource }

    public mutating func update(_ new: [MediaSource], active: String?, at now: TimeInterval) {
        let old = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), isFirst = sources.isEmpty && startedAt.isEmpty
        sources = new.filter(\.hasContent)
        for source in sources {
            let wasPlaying = old[source.id]?.isPlaying ?? false
            if source.isPlaying, !wasPlaying {
                // At launch everything starts at once. Then the one macOS has in front counts as the latest.
                startedAt[source.id] = isFirst && source.id != active ? now - 1 : now
                if chosen != source.id { chosen = nil }
            } else if !source.isPlaying, wasPlaying { stoppedAt[source.id] = now }
        }
        let known = Set(sources.map(\.id))
        startedAt = startedAt.filter { known.contains($0.key) }
        stoppedAt = stoppedAt.filter { known.contains($0.key) }
        if let chosen, !known.contains(chosen) { self.chosen = nil }
        lastShown = current?.id
    }

    public mutating func choose(_ id: String) {
        chosen = sources.contains { $0.id == id } ? id : nil
        lastShown = current?.id
    }

    public var current: MediaSource? {
        func find(_ id: String?) -> MediaSource? { id.flatMap { id in sources.first { $0.id == id } } }
        if let picked = find(chosen) { return picked }
        let playing = sources.filter(\.isPlaying)
        if !playing.isEmpty {
            return playing.max { a, b in
                let x = startedAt[a.id] ?? 0, y = startedAt[b.id] ?? 0
                // Started together: the default one.
                return x == y ? b.bundleID == defaultSource && a.bundleID != defaultSource : x < y
            }
        }
        return sources.first { $0.bundleID == defaultSource } ?? find(lastShown) ?? sources.max { (stoppedAt[$0.id] ?? 0) < (stoppedAt[$1.id] ?? 0) }
    }

    /// Playing, or paused a short while ago.
    public func isFresh(at now: TimeInterval) -> Bool {
        guard let current else { return false }
        return current.isPlaying || stoppedAt[current.id].map { now - $0 < Self.freshness } ?? false
    }
}

/// Numbers from MediaRemote.
public enum MediaCommand: Int, Sendable { case play = 0, pause = 1, toggle = 2, next = 4, previous = 5, toggleShuffle = 6, toggleRepeat = 7, like = 21, seek = 24, setRepeat = 25, setShuffle = 26 }

/// What the player's left button does.
public enum PlayerOption: String, Codable, CaseIterable, Sendable {
    case shuffle, repeats, favorite

    public enum State: Sendable, Equatable {
        case off, on
        /// Only for repeat: the same song again.
        case one

        /// What scripts of players answer.
        public init?(script answer: String) {
            switch answer {
            case "true", "all": self = .on
            case "false", "off": self = .off
            case "one": self = .one
            default: return nil
            }
        }
    }

    public var title: String {
        switch self {
        case .shuffle: "Shuffle"
        case .repeats: "Repeat"
        case .favorite: "Favorite"
        }
    }

    public func symbol(_ state: State) -> String {
        switch self {
        case .shuffle: "shuffle"
        case .repeats: state == .one ? "repeat.1" : "repeat"
        case .favorite: state == .off ? "heart" : "heart.fill"
        }
    }

    /// Off, all, one, and off again.
    public static func nextRepeat(after mode: Int) -> Int { mode == 3 ? 2 : mode == 2 ? 1 : 3 }
}
