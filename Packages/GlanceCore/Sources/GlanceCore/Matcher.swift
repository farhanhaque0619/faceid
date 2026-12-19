import Foundation

public struct MatchScore: Sendable, Equatable {
    public let identityID: UUID
    public let name: String
    /// Similarity to the identity's mean direction.
    public let centroid: Float
    /// Mean similarity to the closest few individual samples.
    public let nearestSamples: Float

    /// The stricter of the two: a face must resemble the person overall *and*
    /// several concrete captures, so no single odd sample can let someone in.
    public var value: Float { min(centroid, nearestSamples) }

    public init(identityID: UUID, name: String, centroid: Float, nearestSamples: Float) {
        self.identityID = identityID
        self.name = name
        self.centroid = centroid
        self.nearestSamples = nearestSamples
    }
}

/// An identity with its centroid precomputed, so a scan doesn't re-average
/// 27 vectors on every frame.
public struct PreparedIdentity: Sendable {
    public let id: UUID
    public let name: String
    let centroid: Embedding
    let samples: [Embedding]

    /// `nil` when the identity must not take part in unlocking: switched off,
    /// empty, or enrolled with a different model.
    public init?(_ identity: FaceIdentity, modelID: String) {
        guard identity.isEnabled, identity.modelID == modelID, !identity.samples.isEmpty,
              let centroid = identity.centroid else { return nil }
        id = identity.id
        name = identity.name
        self.centroid = centroid
        samples = identity.samples.map(\.embedding)
    }
}

public enum FaceMatcher {
    /// Similarity threshold bounds exposed in Settings. The default follows the
    /// reference implementation's value, which was tuned on real devices with
    /// this same model and a centroid-based score.
    public static let defaultThreshold: Float = 0.63
    public static let thresholdRange: ClosedRange<Float> = 0.45...0.85
    static let nearestSampleCount = 3

    public static func score(_ probe: Embedding, against identity: PreparedIdentity) -> MatchScore {
        let nearest = identity.samples.map { probe.similarity(to: $0) }.sorted(by: >).prefix(nearestSampleCount)
        return MatchScore(
            identityID: identity.id, name: identity.name,
            centroid: probe.similarity(to: identity.centroid),
            nearestSamples: nearest.reduce(0, +) / Float(max(nearest.count, 1))
        )
    }

    /// Best-scoring identity, whether or not it clears any threshold.
    public static func best(_ probe: Embedding, in identities: [PreparedIdentity]) -> MatchScore? {
        identities.map { score(probe, against: $0) }.max { $0.value < $1.value }
    }

    public static func isMatch(_ score: MatchScore?, threshold: Float) -> Bool {
        guard let score, threshold.isFinite else { return false }
        // A corrupted or hand-edited preference can't weaken matching below the slider's own floor.
        return score.value >= max(threshold, thresholdRange.lowerBound)
    }
}
