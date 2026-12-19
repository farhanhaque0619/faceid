import CoreGraphics
import Foundation
import Testing
@testable import GlanceCore

private let strong = CueReading(level: 1, confidence: 1)

@Suite struct LivenessEvaluatorTests {
    private func run(_ strictness: LivenessStrictness, frames: Int, _ readings: [LivenessCue: CueReading]) -> LivenessDecision {
        var evaluator = LivenessEvaluator(strictness: strictness)
        for _ in 0..<frames { evaluator.observe(readings) }
        return evaluator.decision
    }

    @Test(arguments: [LivenessCue.glare, .device], [LivenessStrictness.light, .heavy])
    func eitherDenyCueAloneRejects(_ cue: LivenessCue, _ strictness: LivenessStrictness) {
        #expect(run(strictness, frames: 5, [cue: strong]) == .denied(cue))
    }

    @Test func denyOverridesEveryConfirmCue() {
        let all = Dictionary(uniqueKeysWithValues: LivenessCue.allCases.map { ($0, strong) })
        #expect(run(.heavy, frames: 6, all) == .denied(.glare))
    }

    @Test func denyOverridesAnEarlierConfirmation() {
        var evaluator = LivenessEvaluator(strictness: .heavy)
        for _ in 0..<5 { evaluator.observe([.blink: strong]) }
        #expect(evaluator.decision == .accepted(.blink))
        for _ in 0..<3 { evaluator.observe([.device: strong]) }
        #expect(evaluator.decision == .denied(.device))
    }

    @Test func missingConfirmCuesAreNeverAFailure() {
        #expect(run(.light, frames: 30, [:]) == .accepted(nil))
        #expect(run(.heavy, frames: 300, [:]) == .pending)
    }

    @Test(arguments: [LivenessCue.depth, .parallax, .blink])
    func anySingleConfirmCueSatisfiesHeavy(_ cue: LivenessCue) {
        #expect(run(.heavy, frames: 5, [cue: strong]) == .accepted(cue))
    }

    @Test func lightWaitsForDenyCuesToSpeak() {
        #expect(run(.light, frames: 1, [:]) == .pending)
    }

    @Test func offAcceptsImmediately() {
        #expect(LivenessEvaluator(strictness: .off).decision == .accepted(nil))
    }

    @Test func abstentionNeverCounts() {
        #expect(run(.heavy, frames: 20, [.glare: CueReading(level: 1, confidence: 0)]) == .pending)
    }

    @Test func oneGlareFrameIsForgiven() {
        var evaluator = LivenessEvaluator(strictness: .light)
        evaluator.observe([.glare: strong])
        for _ in 0..<10 { evaluator.observe([:]) }
        #expect(evaluator.decision == .accepted(nil))
    }

    @Test func forgettingConfirmationsKeepsDenials() {
        var evaluator = LivenessEvaluator(strictness: .heavy)
        for _ in 0..<5 { evaluator.observe([.blink: strong]) }
        evaluator.forgetConfirmations()
        #expect(evaluator.decision == .pending)
        for _ in 0..<3 { evaluator.observe([.glare: strong]) }
        evaluator.forgetConfirmations()
        #expect(evaluator.decision == .denied(.glare))
    }

    @Test func nonFiniteReadingsAbstain() {
        #expect(CueReading(level: .nan, confidence: .nan) == .abstain)
    }
}

@Suite struct CueMeasurementTests {
    private func turning(flat: Bool, degrees: Double, jitter: CGFloat = 0.15) -> [LivenessFrame] {
        var head = SyntheticHead(flat: flat, jitter: jitter)
        return (0..<24).map { head.frame(at: Double($0) / 15, yaw: sin(Double($0) / 23 * .pi) * degrees * .pi / 180) }
    }

    @Test func realHeadTurnConfirms() {
        let window = turning(flat: false, degrees: 22)
        #expect(CueReadings.depth(window).level > LivenessTuning.standard.depth.level)
        #expect(CueReadings.parallax(window).level > LivenessTuning.standard.parallax.level)
    }

    @Test(arguments: [0.05, 0.15, 0.4, 0.8] as [CGFloat])
    func tiltedPhotoNeverConfirms(_ jitter: CGFloat) {
        let window = turning(flat: true, degrees: 30, jitter: jitter)
        #expect(CueReadings.depth(window).level < LivenessTuning.standard.depth.level)
        #expect(CueReadings.parallax(window).level < LivenessTuning.standard.parallax.level)
    }

    @Test func smallMovementsAbstain() {
        let window = turning(flat: false, degrees: 5)
        #expect(CueReadings.depth(window) == .abstain)
        #expect(CueReadings.parallax(window) == .abstain)
    }

    private func eyes(_ openness: [CGFloat], pitch: [CGFloat]? = nil) -> [LivenessFrame] {
        openness.enumerated().map { i, o in
            LivenessFrame(time: Double(i) / 15, pitch: pitch?[i] ?? 0, leftEyeOpenness: o, rightEyeOpenness: o)
        }
    }

    @Test func blinkIsADipAndRecovery() {
        #expect(CueReadings.blink(eyes([0.4, 0.4, 0.39, 0.2, 0.15, 0.38, 0.4, 0.4])).level == 1)
        #expect(CueReadings.blink(eyes([0.4, 0.41, 0.39, 0.4, 0.4, 0.38, 0.4])) == .abstain)
        #expect(CueReadings.blink(eyes([0.4, 0.4, 0.4, 0.4, 0.15, 0.15, 0.15])) == .abstain, "closing without reopening isn't a blink")
    }

    @Test func winkIsNotABlink() {
        let frames = [0.4, 0.4, 0.4, 0.12, 0.4, 0.4, 0.4].enumerated().map { i, o in
            LivenessFrame(time: Double(i) / 15, pitch: 0, leftEyeOpenness: o, rightEyeOpenness: 0.4)
        }
        #expect(CueReadings.blink(frames) == .abstain)
    }

    @Test func lookingDownIsNotABlink() {
        let dip: [CGFloat] = [0.4, 0.4, 0.4, 0.2, 0.4, 0.4, 0.4]
        #expect(CueReadings.blink(eyes(dip, pitch: [0, 0, 0, 0.4, 0, 0, 0])) == .abstain)
    }

    private func outline(_ r: CGRect, rotated: CGFloat = 0, lean: CGFloat = 0) -> DeviceOutline {
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX + lean, y: r.maxY), CGPoint(x: r.minX + lean, y: r.maxY)]
        let turn = CGAffineTransform(translationX: r.midX, y: r.midY).rotated(by: rotated).translatedBy(x: -r.midX, y: -r.midY)
        return DeviceOutline(corners: corners.map { $0.applying(turn) })!
    }

    @Test func phoneAroundFaceIsADeviceButADoorwayIsNot() {
        let face = CGRect(x: 100, y: 100, width: 100, height: 100)
        let phone = outline(CGRect(x: 80, y: 60, width: 140, height: 220))
        let doorway = outline(CGRect(x: 0, y: 0, width: 500, height: 900))
        let besideFace = outline(CGRect(x: 210, y: 80, width: 140, height: 200))
        func level(_ o: DeviceOutline) -> Float { CueReadings.device(DeviceSample.best(outlines: [o], face: face, eyeLine: 0)).level }
        #expect(level(phone) > 0.9)
        #expect(level(doorway) == 0)
        #expect(level(besideFace) == 0)
        #expect(DeviceSample.best(outlines: [], face: face, eyeLine: 0) == nil)
        #expect(CueReadings.device(DeviceSample.best(outlines: [doorway, phone], face: face, eyeLine: 0)).level > 0.9)
    }

    @Test func deviceMustLineUpWithTheFaceItShows() {
        let face = CGRect(x: 100, y: 100, width: 100, height: 100)
        let box = CGRect(x: 70, y: 60, width: 160, height: 200)
        func level(_ o: DeviceOutline, eyeLine: CGFloat) -> Float { CueReadings.device(DeviceSample.best(outlines: [o], face: face, eyeLine: eyeLine)).level }
        // A tilted phone tilts its picture too.
        #expect(level(outline(box, rotated: 0.5), eyeLine: 0.5) > 0.9)
        // The slanted box a detector fits around a bare, upright head.
        #expect(level(outline(box, rotated: 0.6), eyeLine: 0) == 0)
        // Lopsided outlines are not devices either; slight perspective is fine.
        #expect(level(outline(box, lean: 130), eyeLine: 0) == 0)
        #expect(level(outline(box, lean: 20), eyeLine: 0) > 0.8)
        // Corner order doesn't matter.
        #expect(level(DeviceOutline(corners: outline(box).corners.reversed())!, eyeLine: 0) > 0.9)
        #expect(DeviceOutline(corners: [.zero]) == nil)
    }

    // MARK: Glare on synthetic pixels

    private func faceImage(_ paint: (Int, Int) -> (UInt8, UInt8, UInt8)?) -> GlareSample? {
        let size = 160
        var rng = SeededRandom(3)
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let n = Int.random(in: -6...6, using: &rng)
                let (r, g, b) = paint(x, y) ?? (UInt8(190 + n), UInt8(140 + n), UInt8(115 + n))
                let i = (y * size + x) * 4
                (pixels[i], pixels[i + 1], pixels[i + 2]) = (r, g, b)
            }
        }
        let mask = FaceMask(center: CGPoint(x: 80, y: 80), radiusX: 55, radiusY: 70, holes: [CGRect(x: 45, y: 60, width: 25, height: 14)])
        return pixels.withUnsafeBytes { GlareAnalyzer.analyze(pixels: $0, width: size, height: size, mask: mask, nativeFaceWidth: 300) }
    }

    private let rule = LivenessTuning.standard.glare

    @Test func plainSkinHasNoGlare() {
        #expect(CueReadings.glare(faceImage { _, _ in nil }).level < rule.level)
    }

    @Test func whitePatchOnGlassIsGlare() {
        let sample = faceImage { x, y in (70..<105).contains(x) && (85..<115).contains(y) ? (250, 250, 250) : nil }
        #expect(CueReadings.glare(sample).level > 0.5)
    }

    @Test func blueScreenReflectionIsGlare() {
        let sample = faceImage { x, y in (60..<100).contains(x) && (90..<120).contains(y) ? (170, 190, 225) : nil }
        #expect((sample?.specularFraction ?? 1) == 0)
        #expect(CueReadings.glare(sample).level > 0.5)
    }

    @Test func brightBackgroundAndEyeWhitesAreIgnored() {
        let sample = faceImage { x, y in
            x < 20 || y < 8 || ((48..<66).contains(x) && (62..<71).contains(y)) ? (255, 255, 255) : nil
        }
        #expect(CueReadings.glare(sample).level < rule.level)
    }

    @Test func tinyFacesAbstain() {
        let s = GlareSample(nativeFaceWidth: 40, specularFraction: 0.5, specularConcentration: 1, largestSheenPatch: 0.5)
        #expect(CueReadings.glare(s).confidence == 0)
    }
}

@Suite struct GeometryTests {
    @Test func homographyRecoversAPerspectiveMap() throws {
        let h = LandmarkMath.Homography(m: [1.1, 0.05, 20, -0.04, 0.95, -10, 0.0002, -0.0001, 1])
        let source = [(0, 0), (100, 0), (200, 10), (0, 100), (110, 95), (205, 110), (10, 190), (90, 210)].map { CGPoint(x: $0.0, y: $0.1) }
        let fit = try #require(LandmarkMath.robustHomography(from: source, to: source.map(h.apply)))
        for p in source { #expect(hypot(fit.apply(p).x - h.apply(p).x, fit.apply(p).y - h.apply(p).y) < 1e-3) }
    }

    @Test func similarityRecoversRotationAndScale() throws {
        let t = CGAffineTransform(rotationAngle: 0.3).scaledBy(x: 2, y: 2).translatedBy(x: 5, y: 7)
        let source = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 3, y: 8)]
        let fit = try #require(LandmarkMath.similarity(from: source, to: source.map { $0.applying(t) }))
        for p in source { #expect(hypot(p.applying(fit).x - p.applying(t).x, p.applying(fit).y - p.applying(t).y) < 1e-6) }
    }

    @Test func degenerateInputsFailSafely() {
        let same = [CGPoint](repeating: CGPoint(x: 5, y: 5), count: 8)
        #expect(LandmarkMath.similarity(from: same, to: same) == nil)
        #expect(LandmarkMath.robustHomography(from: same, to: same) == nil)
    }
}
