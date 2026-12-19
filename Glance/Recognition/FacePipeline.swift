import CoreGraphics
import CoreVideo
import GlanceCore
import Vision

/// Everything one camera frame says, with no pixels attached.
nonisolated struct FaceReading: Sendable {
    let face: DetectedFace
    let sharpness: Float
    let brightness: Float
    let liveness: LivenessFrame?
    let embedding: Embedding?
}

/// Detection, alignment, embedding and liveness measurements for one frame.
/// Synchronous: call it on the camera's frame queue.
nonisolated final class FacePipeline: @unchecked Sendable {
    let embedder: any FaceEmbedder
    private let aligner = FaceAligner()

    /// Smaller than this share of the picture's width and nobody is "at" the Mac.
    static let minimumFaceWidth: CGFloat = 0.12

    init(embedder: any FaceEmbedder) { self.embedder = embedder }

    /// Vision and Core ML load their networks at first use, which would make the
    /// first camera frames slow. A scan does that on an empty picture instead,
    /// while the camera is still powering up.
    func warmUp(checksLiveness: Bool) {
        let width = 1920, height = 1080
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &made)
        guard let empty = made else { return }
        let size = CGSize(width: width, height: height), handler = VNImageRequestHandler(cvPixelBuffer: empty)
        FaceDetector.warmUp(handler, imageSize: size, measuresQuality: false)
        if checksLiveness {
            _ = FaceDetector.outlines(handler, imageSize: size)
            _ = aligner.crop(CGRect(x: 700, y: 300, width: 480, height: 480), from: empty, maximumEdge: 256)
        }
        _ = aligner.alignNothing(in: empty).flatMap { try? embedder.embedding(for: $0) }
    }

    /// For unlocking and Face Lab. `nil` when nobody is near.
    func scan(_ buffer: CVPixelBuffer, time: TimeInterval, checksLiveness: Bool = true, measuresQuality: Bool = true) -> FaceReading? {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer)
        guard let face = try? FaceDetector.detect(handler, imageSize: size, measuresQuality: measuresQuality),
              face.normalizedBox.width >= Self.minimumFaceWidth else { return nil }
        let aligned = aligner.align(face, in: buffer)
        var liveness: LivenessFrame?
        if checksLiveness {
            let outlines = FaceDetector.outlines(handler, imageSize: size)
            let device = DeviceSample.best(outlines: outlines, face: face.box, eyeLine: face.eyeLineAngle)
            liveness = self.liveness(face, buffer: buffer, time: time, device: device)
        }
        return FaceReading(
            face: face, sharpness: aligned?.sharpness ?? 0, brightness: aligned?.brightness ?? 0, liveness: liveness,
            embedding: aligned.flatMap { try? embedder.embedding(for: $0) }
        )
    }

    /// For enrollment: quality first. `wantsEmbedding` decides from the cheap
    /// measurements whether this frame deserves an inference.
    func enroll(_ buffer: CVPixelBuffer, wantsEmbedding: (FaceReading) -> Bool) -> FaceReading? {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        guard let face = try? FaceDetector.detect(VNImageRequestHandler(cvPixelBuffer: buffer), imageSize: size) else { return nil }
        let aligned = aligner.align(face, in: buffer)
        let reading = FaceReading(
            face: face, sharpness: aligned?.sharpness ?? 0, brightness: aligned?.brightness ?? 0, liveness: nil, embedding: nil
        )
        guard let aligned, wantsEmbedding(reading) else { return reading }
        return FaceReading(
            face: face, sharpness: aligned.sharpness, brightness: aligned.brightness, liveness: nil,
            embedding: try? embedder.embedding(for: aligned)
        )
    }

    private func liveness(_ face: DetectedFace, buffer: CVPixelBuffer, time: TimeInterval, device: DeviceSample?) -> LivenessFrame {
        LivenessFrame(
            time: time, landmarks: face.points, interocular: face.interocular, yaw: face.yaw, pitch: face.pitch,
            leftEyeOpenness: Self.openness(face.points[.leftEye], angle: face.eyeLineAngle),
            rightEyeOpenness: Self.openness(face.points[.rightEye], angle: face.eyeLineAngle),
            noseOffset: Self.noseOffset(face), glare: glare(face, buffer: buffer), device: device
        )
    }

    /// Eye height over width, measured along the eye line so a tilted head doesn't look like a squint.
    static func openness(_ eye: [CGPoint]?, angle: CGFloat) -> CGFloat? {
        guard let eye, eye.count >= 4 else { return nil }
        let c = cos(angle), s = sin(angle)
        let along = eye.map { $0.x * c + $0.y * s }, across = eye.map { $0.y * c - $0.x * s }
        guard let x0 = along.min(), let x1 = along.max(), let y0 = across.min(), let y1 = across.max(), x1 - x0 > 1 else { return nil }
        return (y1 - y0) / (x1 - x0)
    }

    static func noseOffset(_ face: DetectedFace) -> CGFloat? {
        guard let (a, b) = face.eyes, let nose = face.points[.nose].flatMap(LandmarkMath.centroid), face.interocular > 1 else { return nil }
        let angle = face.eyeLineAngle
        return ((nose.x - (a.x + b.x) / 2) * cos(angle) + (nose.y - (a.y + b.y) / 2) * sin(angle)) / face.interocular
    }

    private func glare(_ face: DetectedFace, buffer: CVPixelBuffer) -> GlareSample? {
        guard let area = Self.skinOval(face) else { return nil }
        let bounds = CGRect(x: area.center.x - area.radiusX * 1.2, y: area.center.y - area.radiusY * 1.2, width: area.radiusX * 2.4, height: area.radiusY * 2.4)
        guard let crop = aligner.crop(bounds, from: buffer, maximumEdge: 256) else { return nil }
        // The crop may have been clipped at the picture's edge, so measure from where it really starts.
        let origin = CGPoint(x: max(0, bounds.integral.minX), y: max(0, bounds.integral.minY))
        func place(_ rect: CGRect) -> CGRect {
            CGRect(
                x: (rect.minX - origin.x) * crop.scale, y: (rect.minY - origin.y) * crop.scale,
                width: rect.width * crop.scale, height: rect.height * crop.scale
            )
        }
        let mask = FaceMask(
            center: CGPoint(x: (area.center.x - origin.x) * crop.scale, y: (area.center.y - origin.y) * crop.scale),
            radiusX: area.radiusX * crop.scale, radiusY: area.radiusY * crop.scale, roll: area.roll, holes: area.holes.map(place)
        )
        return crop.pixels.withUnsafeBytes {
            GlareAnalyzer.analyze(pixels: $0, width: crop.width, height: crop.height, mask: mask, nativeFaceWidth: face.box.width)
        }
    }

    /// The part of the picture that is certainly skin. Walls, lamps, collars and
    /// earbuds beside the face all look like glare, so the oval is fitted inside
    /// the jawline and narrows with it when the head turns.
    static func skinOval(_ face: DetectedFace) -> FaceMask? {
        guard let (a, b) = face.eyes, face.interocular > 8, face.contour.count >= 6,
              let lips = face.points[.outerLips], let mouth = LandmarkMath.centroid(lips) else { return nil }
        let angle = face.eyeLineAngle, c = cos(angle), s = sin(angle)
        let eyeMiddle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        // Upright face coordinates: u along the eye line, v toward the chin.
        func upright(_ p: CGPoint) -> CGPoint {
            let dx = p.x - eyeMiddle.x, dy = p.y - eyeMiddle.y
            return CGPoint(x: dx * c + dy * s, y: dy * c - dx * s)
        }
        let jaw = face.contour.map(upright), drop = upright(mouth).y
        guard let left = jaw.map(\.x).min(), let right = jaw.map(\.x).max(), let chin = jaw.map(\.y).max(), drop > 8, chin > drop else { return nil }
        // From a little above the brows to just above the chin.
        let top = -drop * 0.6, bottom = drop + (chin - drop) * 0.7
        let u = (left + right) / 2, v = (top + bottom) / 2
        // A hole around each eye (lids, lashes, sclera) and the mouth (teeth).
        func hole(_ points: [CGPoint]?, widen: CGFloat, minimumAspect: CGFloat) -> CGRect? {
            guard let points, let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(),
                  let y0 = points.map(\.y).min(), let y1 = points.map(\.y).max(), x1 > x0 else { return nil }
            let width = (x1 - x0) * widen, height = max((y1 - y0) * widen, width * minimumAspect)
            return CGRect(x: (x0 + x1 - width) / 2, y: (y0 + y1 - height) / 2, width: width, height: height)
        }
        return FaceMask(
            center: CGPoint(x: eyeMiddle.x + u * c - v * s, y: eyeMiddle.y + u * s + v * c),
            radiusX: (right - left) / 2 * 0.86, radiusY: (bottom - top) / 2, roll: angle,
            holes: [
                hole(face.points[.leftEye], widen: 1.5, minimumAspect: 0.7), hole(face.points[.rightEye], widen: 1.5, minimumAspect: 0.7),
                hole(lips, widen: 1.1, minimumAspect: 0.35),
            ].compactMap { $0 }
        )
    }
}
