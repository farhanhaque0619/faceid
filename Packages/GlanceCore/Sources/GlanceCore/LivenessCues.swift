// Liveness cues. The five-cue deny/confirm model, and the idea behind each
// measurement, come from the Glance reference implementation
// (https://github.com/jonnyoo/glance, MIT, (c) 2026 Jonathan Zhou).
//
// WHAT THIS CANNOT DO: a webcam has no depth sensor. These cues reject printed
// photos and photos on a phone screen with reasonable confidence. A good video
// of the user blinks, turns and shows parallax, and will pass. Do not describe
// this as Face ID-level security anywhere.

import CoreGraphics
import Foundation

public enum LivenessStrictness: String, Codable, CaseIterable, Sendable {
    case off, light, heavy

    public var title: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .heavy: "Heavy"
        }
    }

    public var summary: String {
        switch self {
        case .off: "No checks. Any photo of you can unlock this Mac."
        case .light: "Rejects faces with screen glare or a phone-shaped frame around them."
        case .heavy: "Also waits for proof of a real face: a blink or a small head turn."
        }
    }
}

public enum LivenessCue: String, CaseIterable, Sendable, Codable {
    case glare, device, depth, parallax, blink

    public enum Role: Sendable { case deny, confirm }

    public var role: Role {
        switch self {
        case .glare, .device: .deny
        case .depth, .parallax, .blink: .confirm
        }
    }

    public var title: String {
        switch self {
        case .glare: "Screen glare"
        case .device: "Device frame"
        case .depth: "Flat vs 3D"
        case .parallax: "Nose parallax"
        case .blink: "Blink"
        }
    }
}

/// A cue's opinion about the current moment. `confidence == 0` is always an
/// abstention: a cue that can't see must not convict or acquit.
public struct CueReading: Sendable, Equatable {
    public let level: Float
    public let confidence: Float
    public static let abstain = CueReading(level: 0, confidence: 0)

    public init(level: Float, confidence: Float) {
        self.level = level.isFinite ? min(1, max(0, level)) : 0
        self.confidence = confidence.isFinite ? min(1, max(0, confidence)) : 0
    }
}

public enum LandmarkRegion: String, CaseIterable, Sendable {
    case leftEye, rightEye, leftBrow, rightBrow, nose, noseCrest, outerLips
}

/// One frame's liveness measurements, free of any Vision types.
public struct LivenessFrame: Sendable {
    public let time: TimeInterval
    /// Image-space points, top-left origin.
    public let landmarks: [LandmarkRegion: [CGPoint]]
    public let interocular: CGFloat
    /// Radians; positive when the nose moves toward image-right.
    public let yaw: CGFloat?
    public let pitch: CGFloat?
    public let leftEyeOpenness: CGFloat?
    public let rightEyeOpenness: CGFloat?
    /// (nose.x - eyeMidpoint.x) / interocular, measured along the eye line.
    public let noseOffset: CGFloat?
    public let glare: GlareSample?
    public let device: DeviceSample?

    public init(
        time: TimeInterval, landmarks: [LandmarkRegion: [CGPoint]] = [:], interocular: CGFloat = 0,
        yaw: CGFloat? = nil, pitch: CGFloat? = nil,
        leftEyeOpenness: CGFloat? = nil, rightEyeOpenness: CGFloat? = nil,
        noseOffset: CGFloat? = nil, glare: GlareSample? = nil, device: DeviceSample? = nil
    ) {
        self.time = time
        self.landmarks = landmarks
        self.interocular = interocular
        self.yaw = yaw
        self.pitch = pitch
        self.leftEyeOpenness = leftEyeOpenness
        self.rightEyeOpenness = rightEyeOpenness
        self.noseOffset = noseOffset
        self.glare = glare
        self.device = device
    }
}

/// Four detected corners, in order around the outline.
public struct DeviceOutline: Sendable, Equatable {
    public let corners: [CGPoint]

    public init?(corners: [CGPoint]) {
        guard corners.count == 4 else { return nil }
        self.corners = corners
    }

    private var edges: [(CGPoint, CGPoint)] { (0..<4).map { (corners[$0], corners[($0 + 1) % 4]) } }

    var area: CGFloat { abs(edges.reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }) / 2 }

    func contains(_ p: CGPoint) -> Bool {
        let sides = edges.map { ($1.x - $0.x) * (p.y - $0.y) - ($1.y - $0.y) * (p.x - $0.x) }
        return sides.allSatisfy { $0 >= 0 } || sides.allSatisfy { $0 <= 0 }
    }

    /// Worst corner's distance from a right angle.
    var skew: CGFloat {
        (0..<4).map { i in
            let a = corners[(i + 3) % 4], b = corners[i], c = corners[(i + 1) % 4]
            let angle = abs(atan2(a.y - b.y, a.x - b.x) - atan2(c.y - b.y, c.x - b.x))
            return abs(min(angle, 2 * .pi - angle) - .pi / 2)
        }.max() ?? .pi
    }

    /// How far the edges are from running along or across `axis`, at most 45 degrees.
    func tilt(from axis: CGFloat) -> CGFloat {
        edges.map { a, b in
            let turn = (atan2(b.y - a.y, b.x - a.x) - axis).truncatingRemainder(dividingBy: .pi / 2)
            let positive = turn < 0 ? turn + .pi / 2 : turn
            return min(positive, .pi / 2 - positive)
        }.reduce(0, +) / 4
    }
}

/// The best device-like rectangle in the frame, described relative to the face.
public struct DeviceSample: Sendable, Equatable {
    /// Share of the face box inside the rectangle.
    public let faceCoverage: CGFloat
    /// Rectangle area divided by face-box area.
    public let relativeArea: CGFloat
    /// Radians between the rectangle's edges and the face's own axes.
    public let tilt: CGFloat
    /// Radians by which the worst corner misses a right angle.
    public let skew: CGFloat

    public init(faceCoverage: CGFloat, relativeArea: CGFloat, tilt: CGFloat = 0, skew: CGFloat = 0) {
        self.faceCoverage = faceCoverage
        self.relativeArea = relativeArea
        self.tilt = tilt
        self.skew = skew
    }

    /// Picks the outline most likely to be a device held around the face.
    /// `eyeLine` is the face's roll in image space.
    public static func best(outlines: [DeviceOutline], face: CGRect, eyeLine: CGFloat) -> DeviceSample? {
        guard face.width > 0, face.height > 0 else { return nil }
        let grid = (0..<64).map { CGPoint(x: face.minX + face.width * (CGFloat($0 % 8) + 0.5) / 8, y: face.minY + face.height * (CGFloat($0 / 8) + 0.5) / 8) }
        return outlines.map { outline in
            DeviceSample(
                faceCoverage: CGFloat(grid.count(where: outline.contains)) / CGFloat(grid.count),
                relativeArea: outline.area / (face.width * face.height), tilt: outline.tilt(from: eyeLine), skew: outline.skew
            )
        }
        .max { CueReadings.deviceLevel($0) < CueReadings.deviceLevel($1) }
    }
}

public enum CueReadings {
    static func ramp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(1, max(0, (value - low) / max(high - low, 1e-6)))
    }

    // MARK: Deny cues (latest frame only)

    /// Skin shines in small scattered spots. Glass shows one sizeable, connected patch.
    static func glare(_ sample: GlareSample?) -> CueReading {
        guard let sample else { return .abstain }
        let specular = ramp(sample.specularFraction, 0.01, 0.08) * (0.3 + 0.7 * ramp(sample.specularConcentration, 0.3, 1))
        let sheen = ramp(sample.largestSheenPatch, 0.02, 0.08)
        // Under ~50 px of real face detail a highlight and a bright cheek look alike.
        let confidence = ramp(sample.nativeFaceWidth, 50, 130)
        return CueReading(level: Float(max(specular, sheen)), confidence: Float(confidence))
    }

    static func device(_ sample: DeviceSample?) -> CueReading {
        guard let sample else { return .abstain }
        return CueReading(level: Float(deviceLevel(sample)), confidence: 1)
    }

    /// High only for a rectangle that holds most of the face and isn't vastly
    /// larger than it. A doorway, window or wall picture behind a real person
    /// fails one of the two tests; a phone held up to the camera passes both.
    ///
    /// Rectangle detectors also fit slanted boxes to a bare head's outline. A
    /// device gives itself away by its right-angled corners and by lining up with
    /// the face it displays, so a slanted or lopsided outline doesn't count.
    static func deviceLevel(_ sample: DeviceSample) -> CGFloat {
        let contains = ramp(sample.faceCoverage, 0.45, 0.9)
        let plausibleSize = 1 - ramp(sample.relativeArea, 7, 12)
        let largeEnough = ramp(sample.relativeArea, 0.5, 0.8)
        let upright = 1 - ramp(sample.tilt, 12 * .pi / 180, 24 * .pi / 180)
        let squareCorners = 1 - ramp(sample.skew, 16 * .pi / 180, 30 * .pi / 180)
        return contains * plausibleSize * largeEnough * upright * squareCorners
    }

    // MARK: Confirm cues (rolling window)

    /// Fits a plane's motion to eyes, brows and lips, then asks whether the nose
    /// obeyed it. On anything flat the nose moves with the plane.
    static func depth(_ window: [LivenessFrame]) -> CueReading {
        guard window.count >= 4, yawRange(window) >= minimumYawRange else { return .abstain }
        var excesses: [CGFloat] = [], coherences: [CGFloat] = []
        let half = max(window.count / 2, 2)
        for start in 0..<(window.count - half) {
            guard let pair = planeResidual(window[start], window[start + half]) else { continue }
            excesses.append(pair.excess)
            coherences.append(pair.coherence)
        }
        guard excesses.count >= 2 else { return .abstain }
        let excess = LandmarkMath.median(excesses), coherence = LandmarkMath.median(coherences)
        // Jitter scatters in every direction; real parallax pushes all nose points one way.
        let structured = ramp(coherence, 0.35, 1)
        return CueReading(
            level: Float(ramp(excess, 1.15, 2.0) * (0.35 + 0.65 * structured)),
            confidence: Float(min(1, CGFloat(excesses.count) / 4) * (0.5 + 0.5 * structured))
        )
    }

    private static func planeResidual(_ a: LivenessFrame, _ b: LivenessFrame) -> (excess: CGFloat, coherence: CGFloat)? {
        guard b.interocular > 0 else { return nil }
        func pairs(_ regions: [LandmarkRegion]) -> ([CGPoint], [CGPoint]) {
            var from: [CGPoint] = [], to: [CGPoint] = []
            for region in regions {
                guard let p = a.landmarks[region], let q = b.landmarks[region], p.count == q.count else { continue }
                from += p
                to += q
            }
            return (from, to)
        }
        let (planeFrom, planeTo) = pairs([.leftEye, .rightEye, .leftBrow, .rightBrow, .outerLips])
        let (eyeFrom, eyeTo) = pairs([.leftEye, .rightEye])
        let (noseFrom, noseTo) = pairs([.nose, .noseCrest])
        guard planeFrom.count >= 8, eyeFrom.count >= 4, noseFrom.count >= 3,
              let plane = LandmarkMath.robustHomography(from: planeFrom, to: planeTo) else { return nil }

        let motion = zip(planeFrom, planeTo).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
            / (CGFloat(planeFrom.count) * b.interocular)
        guard motion >= 0.008 else { return nil }

        // Eyes are rigid, so their misfit is the noise scale; a smile must not set it.
        let noise = LandmarkMath.median(zip(eyeFrom, eyeTo).map {
            hypot($1.x - plane.apply($0).x, $1.y - plane.apply($0).y) / b.interocular
        })
        let offsets = zip(noseFrom, noseTo).map { from, to -> CGVector in
            let predicted = plane.apply(from)
            return CGVector(dx: (to.x - predicted.x) / b.interocular, dy: (to.y - predicted.y) / b.interocular)
        }
        let sizes = offsets.map { hypot($0.dx, $0.dy) }
        let n = CGFloat(offsets.count)
        let mean = hypot(offsets.reduce(0) { $0 + $1.dx } / n, offsets.reduce(0) { $0 + $1.dy } / n)
        let meanSize = sizes.reduce(0, +) / n
        return (LandmarkMath.median(sizes) / max(noise, 0.002), meanSize > 1e-8 ? mean / meanSize : 0)
    }

    /// The nose sticks out, so turning the head slides it along the eye line by
    /// roughly depth x tan(yaw). On a flat picture that ratio never changes.
    static func parallax(_ window: [LivenessFrame]) -> CueReading {
        let points = window.compactMap { frame -> (x: CGFloat, y: CGFloat)? in
            guard let yaw = frame.yaw, let offset = frame.noseOffset else { return nil }
            return (tan(yaw), offset)
        }
        let range = yawRange(window)
        guard points.count >= 4, range >= minimumYawRange else { return .abstain }
        let n = CGFloat(points.count)
        let mx = points.reduce(0) { $0 + $1.x } / n, my = points.reduce(0) { $0 + $1.y } / n
        var xy: CGFloat = 0, xx: CGFloat = 0, yy: CGFloat = 0
        for p in points {
            xy += (p.x - mx) * (p.y - my)
            xx += (p.x - mx) * (p.x - mx)
            yy += (p.y - my) * (p.y - my)
        }
        guard xx > 1e-9, yy > 1e-12 else { return CueReading(level: 0, confidence: 1) }
        let correlation = xy / (xx * yy).squareRoot()
        // Correlation alone would accept microscopic noise that happens to line up.
        // A real nose moves by a large share of its depth, so the slope must be large too.
        let slope = xy / xx
        let level = max(0, correlation) * ramp(slope, 0.1, 0.3)
        return CueReading(level: Float(level), confidence: Float(ramp(range, minimumYawRange * 0.8, minimumYawRange * 1.6)))
    }

    /// Both eyes close and reopen within half a second while the head holds still.
    static func blink(_ window: [LivenessFrame]) -> CueReading {
        let eyes = window.compactMap { frame -> (time: TimeInterval, left: CGFloat, right: CGFloat, pitch: CGFloat)? in
            guard let l = frame.leftEyeOpenness, let r = frame.rightEyeOpenness else { return nil }
            return (frame.time, l, r, frame.pitch ?? 0)
        }
        guard eyes.count >= 5 else { return .abstain }
        func openLevel(_ values: [CGFloat]) -> CGFloat {
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, sorted.count * 7 / 10)]
        }
        let left = openLevel(eyes.map(\.left)), right = openLevel(eyes.map(\.right))
        guard left > 0.05, right > 0.05 else { return .abstain }

        for (i, e) in eyes.enumerated() {
            // Vision's eyelid contour never fully collapses, hence the generous "closed" ratios.
            let l = e.left / left, r = e.right / right
            guard (l + r) / 2 < 0.65, max(l, r) < 0.78 else { continue }
            func isOpen(_ o: (time: TimeInterval, left: CGFloat, right: CGFloat, pitch: CGFloat)) -> Bool {
                // Looking down also narrows the eyes, so the head must hold its pitch.
                o.left / left > 0.8 && o.right / right > 0.8 && abs(o.pitch - e.pitch) < 0.14
            }
            let before = eyes[..<i].last { isOpen($0) }
            let after = eyes[(i + 1)...].first { isOpen($0) }
            if let before, let after, e.time - before.time <= 0.35, after.time - e.time <= 0.35 {
                return CueReading(level: 1, confidence: 1)
            }
        }
        return .abstain
    }

    /// Below about 12 degrees the expected nose shift is smaller than landmark noise.
    static let minimumYawRange: CGFloat = 12 * .pi / 180

    static func yawRange(_ window: [LivenessFrame]) -> CGFloat {
        let yaws = window.compactMap(\.yaw)
        guard yaws.count >= 4, let low = yaws.min(), let high = yaws.max() else { return 0 }
        return high - low
    }
}
