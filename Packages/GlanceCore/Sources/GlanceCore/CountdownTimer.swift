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

    /// Set while this is one part of a focus session.
    public private(set) var focus: Focus?
    public struct Focus: Codable, Sendable, Equatable {
        public var plan: FocusPlan
        /// Counts work and breaks alike, from 0.
        public var step: Int
        public var part: FocusPlan.Part { plan.part(at: step) }
        /// "2 of 4".
        public var round: Int { step / 2 % plan.rounds + 1 }
    }
    public var isBreak: Bool { focus.map { $0.part != .work } ?? false }

    /// As it was set, for the ring and for "again".
    public private(set) var length: TimeInterval
    public private(set) var state: State

    public init(minutes: Int, at now: Date) {
        length = TimeInterval(min(max(minutes, Self.minutesRange.lowerBound), Self.minutesRange.upperBound) * 60)
        state = .running(until: now.addingTimeInterval(length))
    }

    public init(focus plan: FocusPlan, at now: Date) {
        self.init(minutes: plan.minutes(of: .work), at: now)
        focus = Focus(plan: plan, step: 0)
    }

    /// The next part of a focus session. It starts now and not when the last one ended,
    /// so a Mac that slept meanwhile doesn't owe you anything.
    public mutating func next(at now: Date) {
        guard var focus else { return }
        focus.step += 1
        self = CountdownTimer(minutes: focus.plan.minutes(of: focus.part), at: now)
        self.focus = focus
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

/// Work and breaks in turn, with a longer break after some rounds. Runs until you stop it.
public struct FocusPlan: Codable, Sendable, Equatable {
    public enum Part: Sendable { case work, rest, longRest }
    public static let workRange = 1...180, restRange = 1...60, roundsRange = 1...10

    public var work = 25, rest = 5, longRest = 15
    /// How many rounds of work lead to the longer break.
    public var rounds = 4

    public init() {}
    public init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys, _ range: ClosedRange<Int>, _ fallback: Int) -> Int {
            min(max(((try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil) ?? fallback, range.lowerBound), range.upperBound)
        }
        work = read(.work, Self.workRange, work)
        rest = read(.rest, Self.restRange, rest)
        longRest = read(.longRest, Self.restRange, longRest)
        rounds = read(.rounds, Self.roundsRange, rounds)
    }

    public func part(at step: Int) -> Part {
        if step.isMultiple(of: 2) { return .work }
        return (step + 1) / 2 % max(rounds, 1) == 0 ? .longRest : .rest
    }

    public func minutes(of part: Part) -> Int {
        switch part {
        case .work: work
        case .rest: rest
        case .longRest: longRest
        }
    }
}
