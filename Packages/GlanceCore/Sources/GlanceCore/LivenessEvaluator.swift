import Foundation

public struct LivenessTuning: Sendable, Equatable {
    public struct Rule: Sendable, Equatable {
        /// Reading level at which a frame counts.
        public var level: Float
        /// Counted frames needed before the cue fires.
        public var frames: Int
    }

    public var glare = Rule(level: 0.10, frames: 3)
    public var device = Rule(level: 0.35, frames: 3)
    public var depth = Rule(level: 0.25, frames: 2)
    public var parallax = Rule(level: 0.6, frames: 2)
    public var blink = Rule(level: 0.5, frames: 1)
    /// Frames Light mode waits before accepting, so the deny cues get to speak first.
    public var minimumFrames = 4

    public static let standard = LivenessTuning()

    public func rule(for cue: LivenessCue) -> Rule {
        switch cue {
        case .glare: glare
        case .device: device
        case .depth: depth
        case .parallax: parallax
        case .blink: blink
        }
    }
}

public enum LivenessDecision: Sendable, Equatable {
    case pending
    /// `nil` cue: accepted because nothing objected (Light) or checks are off.
    case accepted(LivenessCue?)
    case denied(LivenessCue)
}

public struct CueStatus: Sendable, Equatable {
    public var reading: CueReading = .abstain
    public var framesCounted = 0
    public var hasFired = false

    public init() {}
}

/// Combines cue readings. Two rules matter more than any tuning:
///  1. A fired deny cue wins over everything, for the rest of the scan.
///  2. A missing confirm cue is never evidence of a spoof. It only means "keep
///     looking", because a live person may sit still and not blink.
public struct LivenessEvaluator: Sendable {
    public var strictness: LivenessStrictness
    public var tuning: LivenessTuning
    public private(set) var statuses: [LivenessCue: CueStatus] = [:]
    private var framesSeen = 0

    public init(strictness: LivenessStrictness, tuning: LivenessTuning = .standard) {
        self.strictness = strictness
        self.tuning = tuning
    }

    @discardableResult
    public mutating func observe(_ readings: [LivenessCue: CueReading]) -> LivenessDecision {
        framesSeen += 1
        for cue in LivenessCue.allCases {
            var status = statuses[cue] ?? CueStatus()
            let reading = readings[cue] ?? .abstain
            let rule = tuning.rule(for: cue)
            status.reading = reading
            if reading.confidence > 0, reading.level * (cue.role == .deny ? reading.confidence : 1) >= rule.level {
                // Cumulative rather than consecutive: Vision drops frames mid-scan.
                status.framesCounted += 1
                if status.framesCounted >= rule.frames { status.hasFired = true }
            }
            statuses[cue] = status
        }
        return decision
    }

    public var decision: LivenessDecision {
        if strictness == .off { return .accepted(nil) }
        if let spoof = fired(.deny) { return .denied(spoof) }
        guard framesSeen >= tuning.minimumFrames else { return .pending }
        if strictness == .light { return .accepted(nil) }
        return fired(.confirm).map { .accepted($0) } ?? .pending
    }

    /// Forgets proof of life, but never forgets evidence of a spoof. Used when
    /// the face in front of the camera may have changed: one person's blink must
    /// not vouch for a photo held up afterwards.
    public mutating func forgetConfirmations() {
        for cue in LivenessCue.allCases where cue.role == .confirm { statuses[cue] = nil }
    }

    private func fired(_ role: LivenessCue.Role) -> LivenessCue? {
        LivenessCue.allCases.first { $0.role == role && statuses[$0]?.hasFired == true }
    }
}
