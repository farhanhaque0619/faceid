// End-to-end check of the real capture-to-decision code, minus the camera:
// synthetic heads go through Vision, alignment, Core ML, liveness and the scan
// decision. It proves the pieces fit together and catches sign or scale errors.
// It says nothing about accuracy on real people; docs/QA-CHECKLIST.md covers that.

import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation
import GlanceCore
import ImageIO
import UniformTypeIdentifiers

nonisolated struct Picture: Sendable {
    let pixels: [SIMD3<Float>]
    static let width = 1280, height = 720
    var buffer: CVPixelBuffer { SyntheticHead.pixelBuffer(pixels, width: Self.width, height: Self.height) }

    static func live(_ pose: HeadPose, _ shape: HeadShape = HeadShape(), light: Float = 1) -> Picture {
        Picture(pixels: SyntheticHead.render(width: width, height: height, pose: pose, shape: shape, light: light))
    }

    private func sample(_ x: Float, _ y: Float) -> SIMD3<Float> {
        let x0 = min(Self.width - 2, max(0, Int(x))), y0 = min(Self.height - 2, max(0, Int(y)))
        let fx = min(1, max(0, x - Float(x0))), fy = min(1, max(0, y - Float(y0)))
        func at(_ x: Int, _ y: Int) -> SIMD3<Float> { pixels[y * Self.width + x] }
        return (at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx) * (1 - fy) + (at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx) * fy
    }

    /// This picture printed on a flat sheet, or shown on a phone, and turned in front of the camera.
    enum Surface { case print, poster, phone }

    func shown(on surface: Surface, yaw: Float) -> Picture {
        // Half-size of the visible sheet, in units of picture height. A poster has no edges in view.
        let halfWidth: Float = [.print: 0.62, .poster: 9, .phone: 0.29][surface]!, halfHeight: Float = [.print: 0.47, .poster: 9, .phone: 0.43][surface]!
        let bezel: Float = surface == .phone ? 0.03 : 0
        let c = cos(yaw), s = sin(yaw), distance: Float = 2.6
        var out = [SIMD3<Float>](repeating: .zero, count: pixels.count)
        out.withUnsafeMutableBufferPointer { raw in
            nonisolated(unsafe) let out = raw
            DispatchQueue.concurrentPerform(iterations: Self.height) { y in
                for x in 0..<Self.width {
                    let u = (Float(x) - Float(Self.width) / 2) / Float(Self.height), v = (Float(y) - Float(Self.height) / 2) / Float(Self.height)
                    // Where this pixel's ray meets a sheet turned about its vertical axis.
                    let across = u * distance / (c * distance - u * s), down = v * (distance + across * s) / distance
                    var color = SIMD3<Float>(0.62, 0.60, 0.56) * (0.9 + 0.1 * v)
                    if abs(across) < halfWidth + bezel, abs(down) < halfHeight + bezel {
                        color = abs(across) < halfWidth && abs(down) < halfHeight
                            ? sample(across * Float(Self.height) + Float(Self.width) / 2, down * Float(Self.height) + Float(Self.height) / 2)
                            : [0.03, 0.03, 0.035]
                    }
                    out[y * Self.width + x] = color
                }
            }
        }
        return Picture(pixels: out)
    }
}

@main nonisolated struct PipelineCheck {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ what: String) {
        print(condition ? "  ok    \(what)" : "  FAIL  \(what)")
        if !condition { failures += 1 }
    }

    static func short(_ value: Double) -> String { String(format: "%.1f", value) }

    static func main() async throws {
        let model = try await MLModel.compileModel(at: URL(filePath: CommandLine.arguments[1]))
        let pipeline = FacePipeline(embedder: try ArcFaceEmbedder(contentsOf: model))
        let alice = HeadShape()
        let bob = HeadShape(
            width: 0.62, jaw: 0.60, noseLength: 0.16, noseWidth: 0.15, eyeSpacing: 0.25, browHeight: 0.13, mouthWidth: 0.31,
            skin: [0.50, 0.33, 0.24], hair: [0.05, 0.05, 0.05]
        )

        print("Geometry")
        let front = Picture.live(HeadPose())
        let reading = pipeline.scan(front.buffer, time: 0)
        expect(reading?.embedding != nil, "a frontal face is detected, aligned and embedded")
        let left = pipeline.scan(Picture.live(HeadPose(yaw: 0.35)).buffer, time: 0), right = pipeline.scan(Picture.live(HeadPose(yaw: -0.35)).buffer, time: 0)
        expect((left?.face.yaw ?? 0) > 0.2 && (right?.face.yaw ?? 0) < -0.2, "yaw is positive when the nose moves to image-right")
        expect((left?.liveness?.noseOffset ?? 0) > 0.08 && (right?.liveness?.noseOffset ?? 0) < -0.04, "the nose offset follows yaw")
        let down = pipeline.scan(Picture.live(HeadPose(pitch: 0.3)).buffer, time: 0), up = pipeline.scan(Picture.live(HeadPose(pitch: -0.3)).buffer, time: 0)
        expect((down?.face.pitch ?? 0) > (up?.face.pitch ?? 0) + 0.2, "pitch is positive when looking down")
        if let reading, let anchors = FaceAligner.anchorPoints(reading.face) {
            let t = LandmarkMath.similarity(from: anchors, to: FaceAligner.template)
            let error = zip(anchors, FaceAligner.template).map { p, q in t.map { hypot(p.applying($0).x - q.x, p.applying($0).y - q.y) } ?? 99 }.max() ?? 99
            expect(error < 9, "landmarks land within \(short(error)) px of the ArcFace template")
        }

        print("Recognition")
        var samples: [FaceSample] = []
        for (pose, p) in zip(EnrollmentPose.allCases, [(0, 0), (0, -0.2), (-0.25, -0.15), (-0.3, 0), (-0.25, 0.2), (0, 0.25), (0.25, 0.2), (0.3, 0), (0.25, -0.15)] as [(Float, Float)]) {
            if let e = pipeline.scan(Picture.live(HeadPose(yaw: p.0, pitch: p.1), alice).buffer, time: 0)?.embedding {
                samples.append(FaceSample(embedding: e, pose: pose, quality: 0.5))
            }
        }
        expect(samples.count == 9, "all nine poses give an embedding (\(samples.count))")
        guard let enrolled = PreparedIdentity(FaceIdentity(name: "A", samples: samples, modelID: pipeline.embedder.modelID), modelID: pipeline.embedder.modelID) else {
            print("Couldn't enroll"); exit(1)
        }
        func score(_ shape: HeadShape, _ pose: HeadPose, light: Float = 1) -> Float {
            pipeline.scan(Picture.live(pose, shape, light: light).buffer, time: 0)?.embedding.map { FaceMatcher.score($0, against: enrolled).value } ?? -1
        }
        let same = [score(alice, HeadPose(yaw: 0.1, pitch: 0.05)), score(alice, HeadPose(yaw: -0.12)), score(alice, HeadPose(), light: 0.6)]
        let other = [score(bob, HeadPose()), score(bob, HeadPose(yaw: 0.1))]
        print("        same head \(same), different head \(other)")
        expect(same.min()! > other.max()! + 0.1, "the enrolled head scores above a different one")

        print("Scans")
        func scan(_ strictness: LivenessStrictness, threshold: Float, _ frames: [Picture]) -> (ScanVerdict, ScanSession) {
            var session = ScanSession(configuration: ScanConfiguration(threshold: threshold, strictness: strictness))
            for (i, picture) in frames.enumerated() {
                let time = Double(i) / 15, reading = pipeline.scan(picture.buffer, time: time)
                let verdict = session.observe(FrameObservation(
                    time: time, face: reading?.face.normalizedBox,
                    score: reading?.embedding.map { FaceMatcher.score($0, against: enrolled) }, liveness: reading?.liveness
                ))
                if case .searching = verdict { continue }
                return (verdict, session)
            }
            return (session.timeOut(), session)
        }
        func accepted(_ v: ScanVerdict) -> Bool { if case .accepted = v { true } else { false } }
        func describe(_ r: (ScanVerdict, ScanSession)) -> String {
            let cues = LivenessCue.allCases.map { "\($0.rawValue) \(r.1.liveness.statuses[$0]?.framesCounted ?? 0)" }.joined(separator: ", ")
            return "\(r.0) [\(cues)]"
        }
        let turn = (0..<24).map { HeadPose(yaw: 0.30 * sin(Float($0) / 24 * 2 * .pi)) }
        let still = (0..<20).map { HeadPose(yaw: 0.01 * sin(Float($0))) }
        let blinking = (0..<20).map { HeadPose(eyesClosed: [8: 0.7, 9: 1, 10: 0.8][$0] ?? 0) }
        // Synthetic scores run lower or higher than real ones, so the threshold is set between the two heads.
        let threshold = max(FaceMatcher.thresholdRange.lowerBound, (same.min()! + other.max()!) / 2)

        var result = scan(.heavy, threshold: threshold, turn.map { Picture.live($0) })
        print("        \(describe(result))")
        expect(accepted(result.0), "Heavy accepts a live head that turns")
        result = scan(.heavy, threshold: threshold, blinking.map { Picture.live($0) })
        print("        \(describe(result))")
        expect(accepted(result.0), "Heavy accepts a live head that blinks")
        result = scan(.heavy, threshold: threshold, still.map { Picture.live($0) })
        print("        \(describe(result))")
        expect(result.0 == .rejected(.livenessUnconfirmed), "Heavy keeps waiting on a motionless head, without calling it a spoof")
        result = scan(.light, threshold: threshold, still.map { Picture.live($0) })
        expect(accepted(result.0), "Light accepts a motionless live head")

        // With the checks off a scan measures less, but recognizes exactly the same.
        pipeline.warmUp(checksLiveness: false)
        let full = pipeline.scan(front.buffer, time: 0), brief = pipeline.scan(front.buffer, time: 0, checksLiveness: false, measuresQuality: false)
        let likeness = [full, brief].map { $0?.embedding.map { FaceMatcher.score($0, against: enrolled).value } ?? -1 }
        print("        score with all measurements \(likeness[0]), without \(likeness[1])")
        expect(full?.liveness != nil && brief?.liveness == nil && abs(likeness[0] - likeness[1]) < 0.001, "skipping the liveness measurements doesn't change the match")
        var off = ScanSession(configuration: ScanConfiguration(threshold: threshold, strictness: .off)), verdicts: [ScanVerdict] = []
        for i in 0..<3 {
            let reading = pipeline.scan(front.buffer, time: Double(i) / 24, checksLiveness: false, measuresQuality: false)
            verdicts.append(off.observe(FrameObservation(
                time: Double(i) / 24, face: reading?.face.normalizedBox,
                score: reading?.embedding.map { FaceMatcher.score($0, against: enrolled) }, liveness: nil
            )))
        }
        expect(verdicts.map(accepted) == [false, false, true], "Off still needs three matching frames")

        let swing = (0..<24).map { 0.42 * sin(Float($0) / 24 * 2 * .pi) }
        result = scan(.heavy, threshold: FaceMatcher.thresholdRange.lowerBound, swing.map { front.shown(on: .print, yaw: $0) })
        print("        \(describe(result))")
        expect(!accepted(result.0), "Heavy refuses a printed photo being turned")
        result = scan(.heavy, threshold: FaceMatcher.thresholdRange.lowerBound, swing.map { front.shown(on: .poster, yaw: $0) })
        print("        \(describe(result))")
        expect(LivenessCue.allCases.allSatisfy { $0.role == .deny || result.1.liveness.statuses[$0]?.hasFired != true }, "a flat picture without visible edges earns no proof of life")
        let phone = swing.map { front.shown(on: .phone, yaw: $0 * 0.4) }
        result = scan(.light, threshold: FaceMatcher.thresholdRange.lowerBound, phone)
        print("        \(describe(result))")
        expect(result.0 == .rejected(.spoofSuspected(.device)), "even Light refuses a phone held up to the camera")
        result = scan(.heavy, threshold: 0.85, turn.prefix(40).map { Picture.live($0, bob) })
        expect(!accepted(result.0), "a different head is refused")

        if CommandLine.arguments.count > 2 {
            for (name, picture) in [("live", front), ("printed", front.shown(on: .print, yaw: 0.4)), ("poster", front.shown(on: .poster, yaw: 0.4)), ("phone", phone[4])] {
                save(picture.buffer, to: URL(filePath: CommandLine.arguments[2]).appending(path: "\(name).png"))
            }
        }

        print("Speed")
        let buffer = front.buffer
        for _ in 0..<5 { _ = pipeline.scan(buffer, time: 0) }
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID), wall = ContinuousClock.now
        for _ in 0..<60 { _ = pipeline.scan(buffer, time: 0) }
        let elapsed = (ContinuousClock.now - wall) / .milliseconds(60), busy = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 60e6
        print("        one full frame: \(short(elapsed)) ms elapsed, \(short(busy)) ms of CPU")
        let start = ContinuousClock.now
        for _ in 0..<60 { _ = pipeline.scan(buffer, time: 0, checksLiveness: false, measuresQuality: false) }
        print("        with liveness off: \(short((ContinuousClock.now - start) / .milliseconds(60))) ms elapsed")
        print(failures == 0 ? "All pipeline checks passed." : "\(failures) pipeline checks FAILED.")
        exit(failures == 0 ? 0 : 1)
    }

    static func save(_ buffer: CVPixelBuffer, to url: URL) {
        let image = CIImage(cvPixelBuffer: buffer)
        guard let cg = CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(image, from: image.extent),
              let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, cg, nil)
        CGImageDestinationFinalize(file)
    }
}
