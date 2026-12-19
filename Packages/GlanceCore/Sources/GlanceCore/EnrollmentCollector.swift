import Foundation

public struct EnrollmentFrame: Sendable {
    public var time: TimeInterval
    public var faceCount: Int
    /// Face width as a share of the picture width.
    public var faceWidth: Float
    /// Radians, as Vision reports them: +yaw is a turn to the user's left, +pitch is looking down.
    public var yaw: Float
    public var pitch: Float
    /// Variance of the Laplacian on the aligned face; higher is sharper.
    public var sharpness: Float
    /// Mean brightness of the face, 0...1.
    public var brightness: Float
    public var quality: Float
    /// `nil` until the frame passes the cheap checks, so a bad frame never costs an inference.
    public var embedding: Embedding?

    public init(
        time: TimeInterval, faceCount: Int, faceWidth: Float, yaw: Float, pitch: Float,
        sharpness: Float, brightness: Float, quality: Float, embedding: Embedding? = nil
    ) {
        self.time = time
        self.faceCount = faceCount
        self.faceWidth = faceWidth
        self.yaw = yaw
        self.pitch = pitch
        self.sharpness = sharpness
        self.brightness = brightness
        self.quality = quality
        self.embedding = embedding
    }
}

public enum EnrollmentHint: Sendable, Equatable {
    case noFace, multipleFaces, moveCloser, moveBack, tooDark, tooBright, holdStill, lookStraight
    case pose(EnrollmentPose)
    case turnFurther(EnrollmentPose)
    case tooFar
    case differentPerson
    case holding(EnrollmentPose)
    case complete

    public var message: String {
        switch self {
        case .noFace: "Position your face in the frame"
        case .multipleFaces: "Only one person should be in view"
        case .moveCloser: "Move a little closer"
        case .moveBack: "Move back a little"
        case .tooDark: "Too dark. Face a light source"
        case .tooBright: "Too bright. Turn away from the light"
        case .holdStill: "Hold still for a moment"
        case .lookStraight: "Look straight at the camera"
        case .pose(let pose): pose.instruction
        case .turnFurther(let pose): "A bit further. \(pose.instruction)"
        case .tooFar: "That's too far. Come back a little"
        case .differentPerson: "That doesn't look like the same person"
        case .holding: "Hold it there"
        case .complete: "All angles captured"
        }
    }
}

/// Guided nine-pose capture. Only frames that are sharp, well lit, close enough
/// and actually at the requested angle are kept.
public struct EnrollmentCollector: Sendable {
    public struct Limits: Sendable {
        public var faceWidth: ClosedRange<Float> = 0.17...0.62
        public var brightness: ClosedRange<Float> = 0.16...0.90
        public var sharpness: Float = 35
        public var quality: Float = 0.2
        public var maximumSpeed: Float = 0.9
        public init() {}
    }

    public static let samplesPerPose = 3
    static let sampleSpacing: TimeInterval = 0.12
    /// Head turn, from neutral, that fills a direction.
    static let yawReach: Float = 0.28
    static let pitchDownReach: Float = 0.20
    static let pitchUpReach: Float = 0.17
    static let maximumYaw: Float = 0.75
    static let maximumPitch: Float = 0.65
    /// Far below any unlock threshold; only catches a different person leaning in.
    static let samePersonFloor: Float = 0.25

    public private(set) var samples: [FaceSample] = []
    public private(set) var hint: EnrollmentHint = .noFace
    public var limits = Limits()

    private var neutral: (yaw: Float, pitch: Float)?
    private var neutralReadings: [(yaw: Float, pitch: Float)] = []
    private var lastSampleAt: TimeInterval = -.infinity
    private var lastPose: (yaw: Float, pitch: Float, time: TimeInterval)?

    public init() {}

    public func count(for pose: EnrollmentPose) -> Int { samples.count { $0.pose == pose } }
    public func isFilled(_ pose: EnrollmentPose) -> Bool { count(for: pose) >= Self.samplesPerPose }
    public var isComplete: Bool { EnrollmentPose.allCases.allSatisfy(isFilled) }
    public var progress: Double { Double(samples.count) / Double(EnrollmentPose.allCases.count * Self.samplesPerPose) }
    /// The pose to ask for next. Others are still accepted if the user gets there first.
    public var nextPose: EnrollmentPose? { EnrollmentPose.allCases.first { !isFilled($0) } }

    /// Cheap checks. Returns the pose this frame would fill, meaning it is worth
    /// computing an embedding and calling `commit`.
    public mutating func evaluate(_ frame: EnrollmentFrame) -> EnrollmentPose? {
        guard let next = nextPose else { return reject(.complete) }
        guard frame.faceCount > 0 else {
            lastPose = nil
            return reject(.noFace)
        }
        guard frame.faceCount == 1 else { return reject(.multipleFaces) }
        guard frame.faceWidth >= limits.faceWidth.lowerBound else { return reject(.moveCloser) }
        guard frame.faceWidth <= limits.faceWidth.upperBound else { return reject(.moveBack) }
        guard frame.brightness >= limits.brightness.lowerBound else { return reject(.tooDark) }
        guard frame.brightness <= limits.brightness.upperBound else { return reject(.tooBright) }

        let previous = lastPose
        lastPose = (frame.yaw, frame.pitch, frame.time)
        guard let pose = pose(for: frame, next: next) else { return nil }

        if let previous, frame.time > previous.time {
            let speed = hypot(frame.yaw - previous.yaw, frame.pitch - previous.pitch) / Float(frame.time - previous.time)
            guard speed <= limits.maximumSpeed else { return reject(.holdStill) }
        }
        guard frame.sharpness >= limits.sharpness, frame.quality >= limits.quality else { return reject(.holdStill) }
        hint = .holding(pose)
        return frame.time - lastSampleAt >= Self.sampleSpacing ? pose : nil
    }

    /// Stores the embedding for a frame that `evaluate` approved.
    @discardableResult
    public mutating func commit(_ frame: EnrollmentFrame, pose: EnrollmentPose, date: Date = Date()) -> Bool {
        guard let embedding = frame.embedding, !isFilled(pose) else { return false }
        if let center = Embedding.centroid(of: samples.filter { $0.pose == .center }.map(\.embedding)),
           embedding.similarity(to: center) < Self.samePersonFloor {
            hint = .differentPerson
            return false
        }
        samples.append(FaceSample(embedding: embedding, pose: pose, quality: frame.quality, capturedAt: date))
        lastSampleAt = frame.time
        if pose == .center {
            neutralReadings.append((frame.yaw, frame.pitch))
            if isFilled(.center) {
                let n = Float(neutralReadings.count)
                neutral = (neutralReadings.reduce(0) { $0 + $1.yaw } / n, neutralReadings.reduce(0) { $0 + $1.pitch } / n)
            }
        }
        hint = nextPose.map { .pose($0) } ?? .complete
        return true
    }

    /// Head direction from neutral in the user's mirrored view; length 1 fills a pose.
    public func turn(yaw: Float, pitch: Float) -> SIMD2<Float>? {
        guard let neutral else { return nil }
        let down = pitch - neutral.pitch
        return [-(yaw - neutral.yaw) / Self.yawReach, -down / (down > 0 ? Self.pitchDownReach : Self.pitchUpReach)]
    }

    private mutating func pose(for frame: EnrollmentFrame, next: EnrollmentPose) -> EnrollmentPose? {
        guard next != .center, let turn = turn(yaw: frame.yaw, pitch: frame.pitch) else {
            return abs(frame.yaw) <= 0.25 && abs(frame.pitch) <= 0.3 ? .center : reject(.lookStraight)
        }
        guard abs(frame.yaw) <= Self.maximumYaw, abs(frame.pitch) <= Self.maximumPitch else { return reject(.tooFar) }
        let length = (turn * turn).sum().squareRoot()
        let toward = { (pose: EnrollmentPose) -> Float in
            guard let d = pose.direction, length > 0 else { return 0 }
            return (turn * d).sum() / length
        }
        guard let nearest = EnrollmentPose.directional.max(by: { toward($0) < toward($1) }), length >= 1 else {
            // Halfway there in the right direction deserves "further", not a repeat of the prompt.
            return reject(length > 0.45 && toward(next) > 0.8 ? .turnFurther(next) : .pose(next))
        }
        return isFilled(nearest) ? reject(.pose(next)) : nearest
    }

    private mutating func reject(_ hint: EnrollmentHint) -> EnrollmentPose? {
        self.hint = hint
        return nil
    }
}
