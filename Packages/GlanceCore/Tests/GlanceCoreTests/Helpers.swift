import CoreGraphics
import Foundation
@testable import GlanceCore

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum Make {
    static let model = "test-model"

    static func embedding(_ seed: UInt64) -> Embedding {
        var rng = SeededRandom(seed)
        return Embedding(raw: (0..<512).map { _ in Float.random(in: -1...1, using: &rng) })!
    }

    /// A vector whose cosine similarity to `base` is exactly `cosine`.
    static func embedding(near base: Embedding, cosine: Float, seed: UInt64 = 99) -> Embedding {
        let other = embedding(seed)
        let along = other.similarity(to: base)
        let orthogonal = Embedding(raw: zip(other.values, base.values).map { $0 - along * $1 })!
        let sine = (1 - cosine * cosine).squareRoot()
        return Embedding(raw: zip(base.values, orthogonal.values).map { cosine * $0 + sine * $1 })!
    }

    static func identity(_ base: Embedding, name: String = "Sam", enabled: Bool = true, model: String = Make.model) -> FaceIdentity {
        let samples = EnrollmentPose.allCases.enumerated().map { index, pose in
            FaceSample(embedding: embedding(near: base, cosine: 0.97, seed: UInt64(1000 + index)), pose: pose, quality: 0.6)
        }
        return FaceIdentity(name: name, samples: samples, isEnabled: enabled, modelID: model)
    }

    static let face = CGRect(x: 0.35, y: 0.3, width: 0.3, height: 0.4)

    static func score(_ value: Float, id: UUID, name: String = "Sam") -> MatchScore {
        MatchScore(identityID: id, name: name, centroid: value, nearestSamples: value)
    }

    static func acceptance(time: TimeInterval, cue: LivenessCue? = .blink) -> ScanAcceptance {
        ScanAcceptance(identityID: UUID(), name: "Sam", score: 0.8, confirmedBy: cue, time: time)
    }

    /// Evidence that passes every gate.
    static func evidence(now: TimeInterval = 100) -> UnlockEvidence {
        UnlockEvidence(
            now: now, sessionAuthorized: true, screenIsLocked: true, sessionOnConsole: true,
            acceptance: acceptance(time: now - 0.05), strictness: .heavy, accessibilityGranted: true,
            place: .notRequired, isPaused: false, isCoolingDown: false, passwordTrusted: true, userIsTyping: false
        )
    }
}

/// A coarse 3D head, projected through a pinhole camera. `flat` squashes it onto
/// a plane, which is what any photo or screen is.
struct SyntheticHead {
    var flat: Bool
    var jitter: CGFloat = 0.15
    var rng = SeededRandom(7)

    private static let shape: [LandmarkRegion: [(Double, Double, Double)]] = {
        func ring(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ z: Double, _ n: Int) -> [(Double, Double, Double)] {
            (0..<n).map { i in
                let a = 2 * Double.pi * Double(i) / Double(n)
                return (cx + rx * cos(a), cy + ry * sin(a), z)
            }
        }
        return [
            .leftEye: ring(-32, 0, 14, 6, 0, 6), .rightEye: ring(32, 0, 14, 6, 0, 6),
            .leftBrow: [(-50, -18, -3), (-40, -23, 2), (-28, -22, 4), (-16, -18, 5)],
            .rightBrow: [(16, -18, 5), (28, -22, 4), (40, -23, 2), (50, -18, -3)],
            .outerLips: ring(0, 68, 25, 10, 6, 10),
            .nose: [(-14, 38, 12), (-8, 42, 22), (0, 40, 34), (8, 42, 22), (14, 38, 12)],
            .noseCrest: [(0, 0, 10), (0, 14, 20), (0, 28, 30)],
        ]
    }()

    mutating func frame(at time: TimeInterval, yaw: Double, openness: CGFloat = 0.4) -> LivenessFrame {
        var landmarks: [LandmarkRegion: [CGPoint]] = [:]
        for region in LandmarkRegion.allCases {
            landmarks[region] = (Self.shape[region] ?? []).map { x, y, depth in
                let z = flat ? 0 : depth
                let rx = x * cos(yaw) + z * sin(yaw), rz = -x * sin(yaw) + z * cos(yaw)
                let s = 900 / (600 - rz)
                return CGPoint(
                    x: 640 + rx * s + .random(in: -jitter...jitter, using: &rng),
                    y: 360 + y * s + .random(in: -jitter...jitter, using: &rng)
                )
            }
        }
        let l = LandmarkMath.centroid(landmarks[.leftEye]!)!, r = LandmarkMath.centroid(landmarks[.rightEye]!)!
        let nose = LandmarkMath.centroid(landmarks[.nose]!)!
        let iod = hypot(r.x - l.x, r.y - l.y)
        return LivenessFrame(
            time: time, landmarks: landmarks, interocular: iod, yaw: yaw, pitch: 0,
            leftEyeOpenness: openness, rightEyeOpenness: openness,
            noseOffset: (nose.x - (l.x + r.x) / 2) / iod
        )
    }
}
