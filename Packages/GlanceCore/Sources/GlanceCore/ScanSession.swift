import CoreGraphics
import Foundation

/// Everything measured from one processed camera frame.
public struct FrameObservation: Sendable {
    public let time: TimeInterval
    /// Normalized face box, or `nil` when nobody is prominent in frame.
    public let face: CGRect?
    /// Best score against enabled identities, whether or not it is good enough.
    public let score: MatchScore?
    public let liveness: LivenessFrame?

    public init(time: TimeInterval, face: CGRect?, score: MatchScore?, liveness: LivenessFrame?) {
        self.time = time
        self.face = face
        self.score = score
        self.liveness = liveness
    }
}

public struct ScanAcceptance: Sendable, Equatable {
    public let identityID: UUID
    public let name: String
    public let score: Float
    public let confirmedBy: LivenessCue?
    public let time: TimeInterval
}

public enum ScanRejection: Sendable, Equatable {
    case noFace
    case notRecognized
    case spoofSuspected(LivenessCue)
    case livenessUnconfirmed

    /// Nobody in front of the camera is not an attack, so it never counts toward the cooldown.
    public var countsAsFailure: Bool { self != .noFace }
}

public enum ScanProgress: Sendable, Equatable {
    case looking
    case comparing
    /// Recognized, waiting for a blink or head turn.
    case awaitingLiveness
}

public enum ScanVerdict: Sendable, Equatable {
    case searching(ScanProgress)
    case accepted(ScanAcceptance)
    case rejected(ScanRejection)
}

public struct ScanConfiguration: Sendable {
    public var threshold: Float
    public var strictness: LivenessStrictness
    public var tuning: LivenessTuning
    /// Consecutive matching frames needed; one lucky frame never unlocks.
    public var requiredMatchFrames = 3
    /// How long a stranger may be in view before the scan gives up on them.
    public var wrongFaceGrace: TimeInterval = 2

    public init(threshold: Float, strictness: LivenessStrictness, tuning: LivenessTuning = .standard) {
        self.threshold = threshold
        self.strictness = strictness
        self.tuning = tuning
    }
}

/// Decides one scan, frame by frame. Recognition and liveness are judged
/// independently and both must pass, but they must also be about the *same*
/// face: proof of life only accumulates while that face matches, and is thrown
/// away whenever the face could have been swapped.
public struct ScanSession: Sendable {
    public let configuration: ScanConfiguration
    public private(set) var liveness: LivenessEvaluator
    public private(set) var lastScore: MatchScore?
    public private(set) var verdict: ScanVerdict = .searching(.looking)

    private var window: [LivenessFrame] = []
    private var streakIdentity: UUID?
    private var streak = 0
    private var missesInARow = 0
    private var wrongSince: TimeInterval?
    private var lastFace: (box: CGRect, time: TimeInterval)?
    private var sawFace = false
    private var sawMatch = false

    static let windowLength: TimeInterval = 2
    static let faceGap: TimeInterval = 0.5
    static let toleratedMisses = 2

    public init(configuration: ScanConfiguration) {
        self.configuration = configuration
        liveness = LivenessEvaluator(strictness: configuration.strictness, tuning: configuration.tuning)
    }

    public mutating func observe(_ frame: FrameObservation) -> ScanVerdict {
        // Verdicts are final; a late frame can't revive a rejected scan.
        guard case .searching = verdict else { return verdict }

        guard let face = frame.face else {
            if let last = lastFace, frame.time - last.time > Self.faceGap { breakTrack() }
            streak = 0
            wrongSince = nil
            return settle(.searching(sawFace ? .comparing : .looking))
        }
        if let last = lastFace, !Self.isSameFace(last.box, face) || frame.time - last.time > Self.faceGap { breakTrack() }
        lastFace = (face, frame.time)
        sawFace = true
        lastScore = frame.score

        let matched = FaceMatcher.isMatch(frame.score, threshold: configuration.threshold)
        if matched, let score = frame.score {
            sawMatch = true
            missesInARow = 0
            wrongSince = nil
            if streakIdentity != score.identityID {
                // A different enrolled person: their liveness has to be earned separately.
                if streakIdentity != nil { breakTrack() }
                streakIdentity = score.identityID
                streak = 0
            }
            streak += 1
        } else {
            streak = 0
            missesInARow += 1
            if missesInARow > Self.toleratedMisses { forgetProofOfLife() }
            if wrongSince == nil { wrongSince = frame.time }
        }

        if let livenessFrame = frame.liveness {
            // Frames before the first match never enter the window, so a stranger's
            // own blink is worthless to them.
            let trusted = matched || (streakIdentity != nil && missesInARow <= Self.toleratedMisses)
            if trusted {
                window.append(livenessFrame)
                window.removeAll { livenessFrame.time - $0.time > Self.windowLength }
            }
            liveness.observe([
                .glare: CueReadings.glare(livenessFrame.glare),
                .device: CueReadings.device(livenessFrame.device),
                .depth: trusted ? CueReadings.depth(window) : .abstain,
                .parallax: trusted ? CueReadings.parallax(window) : .abstain,
                .blink: trusted ? CueReadings.blink(window) : .abstain,
            ])
        }

        // Order matters: a spoof verdict beats a match, always.
        if case .denied(let cue) = liveness.decision { return settle(.rejected(.spoofSuspected(cue))) }
        if matched, streak >= configuration.requiredMatchFrames, let score = frame.score {
            if case .accepted(let cue) = liveness.decision {
                return settle(.accepted(ScanAcceptance(
                    identityID: score.identityID, name: score.name, score: score.value, confirmedBy: cue, time: frame.time
                )))
            }
            return settle(.searching(.awaitingLiveness))
        }
        if let wrongSince, frame.time - wrongSince >= configuration.wrongFaceGrace {
            return settle(.rejected(.notRecognized))
        }
        return settle(.searching(.comparing))
    }

    /// The scan ran out of time.
    public mutating func timeOut() -> ScanVerdict {
        guard case .searching = verdict else { return verdict }
        return settle(.rejected(!sawFace ? .noFace : sawMatch ? .livenessUnconfirmed : .notRecognized))
    }

    private mutating func settle(_ next: ScanVerdict) -> ScanVerdict {
        verdict = next
        return next
    }

    private mutating func breakTrack() {
        streak = 0
        streakIdentity = nil
        forgetProofOfLife()
    }

    private mutating func forgetProofOfLife() {
        window.removeAll()
        liveness.forgetConfirmations()
    }

    /// Frames are tens of milliseconds apart: a real head can't cross a quarter of
    /// the picture or change size by half in that time, but a swapped photo can.
    static func isSameFace(_ a: CGRect, _ b: CGRect) -> Bool {
        guard a.width > 0, b.width > 0 else { return false }
        let ratio = a.width / b.width
        return hypot(a.midX - b.midX, a.midY - b.midY) < 0.25 && ratio > 0.6 && ratio < 1.67
    }
}
