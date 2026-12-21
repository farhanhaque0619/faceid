import Foundation

/// One countdown. Kept as the time it ends at, so nothing has to count while it runs
/// and sleep or a restart of the app doesn't disturb it.
public struct CountdownTimer: Codable, Sendable, Equatable {
    public enum State: Codable, Sendable, Equatable {
        case running(until: Date)
        case paused(left: TimeInterval)
        case finished(at: Date)
    }

    public static let presets = [1, 5, 10, 15, 25, 45, 60], minutesRange = 1...600
    /// A timer that ended longer ago, while the Mac was off, isn't worth an alarm.
    public static let grace: TimeInterval = 600

    /// As it was set, for the ring and for "again".
    public private(set) var length: TimeInterval
    public private(set) var state: State

    public init(minutes: Int, at now: Date) {
        length = TimeInterval(min(max(minutes, Self.minutesRange.lowerBound), Self.minutesRange.upperBound) * 60)
        state = .running(until: now.addingTimeInterval(length))
    }

    public var end: Date? { if case .running(let end) = state { end } else { nil } }
    public var isFinished: Bool { if case .finished = state { true } else { false } }

    public func left(at now: Date) -> TimeInterval {
        switch state {
        case .running(let end): max(0, end.timeIntervalSince(now))
        case .paused(let left): left
        case .finished: 0
        }
    }

    /// From 1 down to 0.
    public func fraction(at now: Date) -> Double { length > 0 ? min(1, left(at: now) / length) : 0 }

    public mutating func toggle(at now: Date) {
        switch state {
        case .running: state = .paused(left: left(at: now))
        case .paused(let left): state = .running(until: now.addingTimeInterval(left))
        case .finished: break
        }
    }

    public mutating func add(minutes: Int, at now: Date) {
        let more = TimeInterval(minutes * 60), limit = TimeInterval(Self.minutesRange.upperBound * 60), left = min(left(at: now) + more, limit)
        switch state {
        case .running: state = .running(until: now.addingTimeInterval(left))
        case .paused: state = .paused(left: left)
        case .finished: return
        }
        length = max(length, left)
    }

    /// Says whether it ended just now.
    public mutating func advance(to now: Date) -> Bool {
        guard case .running(let end) = state, end <= now else { return false }
        state = .finished(at: end)
        return true
    }

    public func isStale(at now: Date) -> Bool { if case .finished(let end) = state { now.timeIntervalSince(end) > Self.grace } else { false } }

    /// 4:32. Counts the second that has begun, so a new timer starts at its full length.
    public static func text(_ left: TimeInterval) -> String { MediaSource.clock((left - 0.001).rounded(.up)) }
    /// "25 min", "1 hr 15 min".
    public static func name(_ length: TimeInterval) -> String {
        let minutes = Int((length / 60).rounded()), hours = minutes / 60
        return [hours > 0 ? "\(hours) hr" : nil, minutes % 60 > 0 || hours == 0 ? "\(minutes % 60) min" : nil].compactMap { $0 }.joined(separator: " ")
    }
}
