import Foundation

/// The nine guided head directions. `center` is captured first and becomes the
/// neutral pose every other direction is measured from.
public enum EnrollmentPose: String, Codable, CaseIterable, Sendable {
    case center, up, upRight, right, downRight, down, downLeft, left, upLeft

    public static let directional: [EnrollmentPose] = allCases.filter { $0 != .center }

    /// Unit vector in the user's mirrored view: +x is the user's right, +y is up.
    public var direction: SIMD2<Float>? {
        let d = Float(0.5).squareRoot()
        switch self {
        case .center: return nil
        case .up: return [0, 1]
        case .upRight: return [d, d]
        case .right: return [1, 0]
        case .downRight: return [d, -d]
        case .down: return [0, -1]
        case .downLeft: return [-d, -d]
        case .left: return [-1, 0]
        case .upLeft: return [-d, d]
        }
    }

    public var instruction: String {
        switch self {
        case .center: "Look straight at the camera"
        case .up: "Tilt your head up"
        case .upRight: "Look up and to your right"
        case .right: "Turn your head right"
        case .downRight: "Look down and to your right"
        case .down: "Tilt your head down"
        case .downLeft: "Look down and to your left"
        case .left: "Turn your head left"
        case .upLeft: "Look up and to your left"
        }
    }
}

public struct FaceSample: Codable, Sendable, Equatable {
    public let embedding: Embedding
    public let pose: EnrollmentPose
    public let quality: Float
    public let capturedAt: Date

    public init(embedding: Embedding, pose: EnrollmentPose, quality: Float, capturedAt: Date = Date()) {
        self.embedding = embedding
        self.pose = pose
        self.quality = quality
        self.capturedAt = capturedAt
    }
}

public enum EnrollmentGrade: String, Sendable {
    case good = "Good", fair = "Fair", poor = "Poor"
}

/// One enrolled look: a person, or a version of a person ("With glasses").
///
/// Both the per-pose samples and their centroid are used. The centroid alone
/// blurs nine poses into a direction nobody's face actually occupies; samples
/// alone let one odd capture match a stranger. Scoring needs both to agree.
public struct FaceIdentity: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var samples: [FaceSample]
    public var isEnabled: Bool
    /// Embeddings from different models live in unrelated spaces, so an identity
    /// made by another model is kept but never matched.
    public let modelID: String
    public let createdAt: Date
    public var lastUnlockAt: Date?

    public init(
        id: UUID = UUID(), name: String, samples: [FaceSample], isEnabled: Bool = true,
        modelID: String, createdAt: Date = Date(), lastUnlockAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.samples = samples
        self.isEnabled = isEnabled
        self.modelID = modelID
        self.createdAt = createdAt
        self.lastUnlockAt = lastUnlockAt
    }

    public var centroid: Embedding? { Embedding.centroid(of: samples.map(\.embedding)) }

    /// Mean Vision capture quality, penalized when poses are missing.
    public var grade: EnrollmentGrade {
        guard !samples.isEmpty else { return .poor }
        let quality = samples.map(\.quality).reduce(0, +) / Float(samples.count)
        let coverage = Float(Set(samples.map(\.pose)).count) / Float(EnrollmentPose.allCases.count)
        let score = quality * (0.5 + 0.5 * coverage)
        return score >= 0.45 ? .good : score >= 0.32 ? .fair : .poor
    }
}
