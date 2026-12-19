import CoreGraphics
import CoreImage
import CoreVideo
import GlanceCore

/// A face warped onto the 112x112 ArcFace template, plus its image quality.
nonisolated struct AlignedFace: @unchecked Sendable {
    let pixels: CVPixelBuffer
    /// Variance of the Laplacian; higher is sharper.
    let sharpness: Float
    /// 0...1.
    let brightness: Float
}

/// ArcFace only works on faces placed exactly like its training data: eyes, nose
/// and mouth corners at fixed positions. Rotation, scale and shift only, so the
/// face's own proportions are never distorted.
nonisolated final class FaceAligner: @unchecked Sendable {
    static let size = 112

    /// InsightFace's standard template, image-left points first.
    static let template = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    private let context: CIContext
    private let pool: CVPixelBufferPool?

    init() {
        // No color management: the model was trained on plain gamma-encoded pixel
        // values, and converting through a linear space would change them.
        context = CIContext(options: [
            .workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false, .highQualityDownsample: true,
        ])
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Self.size, kCVPixelBufferHeightKey: Self.size,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &pool)
        self.pool = pool
    }

    static func anchorPoints(_ face: DetectedFace) -> [CGPoint]? {
        guard let eyes = face.eyes, let nose = face.points[.nose].flatMap(LandmarkMath.centroid),
              let lips = face.points[.outerLips], lips.count >= 4 else { return nil }
        // Mouth corners are the extremes along the eye line, so a tilted head doesn't pick a lip instead.
        let axis = CGVector(dx: eyes.1.x - eyes.0.x, dy: eyes.1.y - eyes.0.y)
        func along(_ p: CGPoint) -> CGFloat { p.x * axis.dx + p.y * axis.dy }
        guard let left = lips.min(by: { along($0) < along($1) }), let right = lips.max(by: { along($0) < along($1) }) else { return nil }
        return [eyes.0, eyes.1, nose, left, right]
    }

    /// `nil` without full landmarks. A loosely cropped face would produce a poor
    /// embedding, and "no answer" is safer than a bad one.
    func align(_ face: DetectedFace, in buffer: CVPixelBuffer) -> AlignedFace? {
        Self.anchorPoints(face).flatMap { align($0, in: buffer) }
    }

    /// A face-sized piece from the middle of any picture, to warm up with.
    func alignNothing(in buffer: CVPixelBuffer) -> AlignedFace? {
        let x = CGFloat(CVPixelBufferGetWidth(buffer)) / 2, y = CGFloat(CVPixelBufferGetHeight(buffer)) / 2
        return align(Self.template.map { CGPoint(x: x + ($0.x - 56) * 3, y: y + ($0.y - 56) * 3) }, in: buffer)
    }

    private func align(_ source: [CGPoint], in buffer: CVPixelBuffer) -> AlignedFace? {
        // Core Image's origin is bottom-left.
        let height = CGFloat(CVPixelBufferGetHeight(buffer)), size = CGFloat(Self.size)
        guard let transform = LandmarkMath.similarity(
            from: source.map { CGPoint(x: $0.x, y: height - $0.y) }, to: Self.template.map { CGPoint(x: $0.x, y: size - $0.y) }
        ), let pool else { return nil }
        var target: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target)
        guard let target else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let image = CIImage(cvPixelBuffer: buffer).clampedToExtent().transformed(by: transform, highQualityDownsample: true).cropped(to: bounds)
        context.render(image, to: target, bounds: bounds, colorSpace: nil)
        let (sharpness, brightness) = Self.measure(target)
        return AlignedFace(pixels: target, sharpness: sharpness, brightness: brightness)
    }

    /// Tightly packed RGBX, top row first, no edge longer than `maximumEdge`.
    func crop(_ rect: CGRect, from buffer: CVPixelBuffer, maximumEdge: CGFloat) -> (pixels: [UInt8], width: Int, height: Int, scale: CGFloat)? {
        let width = CGFloat(CVPixelBufferGetWidth(buffer)), height = CGFloat(CVPixelBufferGetHeight(buffer))
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard area.width > 16, area.height > 16 else { return nil }
        let scale = min(1, maximumEdge / max(area.width, area.height))
        let w = Int(area.width * scale), h = Int(area.height * scale)
        let transform = CGAffineTransform(translationX: -area.minX, y: -(height - area.maxY)).concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let image = CIImage(cvPixelBuffer: buffer).transformed(by: transform, highQualityDownsample: true)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
        }
        return (pixels, w, h, scale)
    }

    private static func measure(_ buffer: CVPixelBuffer) -> (sharpness: Float, brightness: Float) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return (0, 0) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var gray = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<size {
                gray[y * size + x] = 0.114 * Float(row[x * 4]) + 0.587 * Float(row[x * 4 + 1]) + 0.299 * Float(row[x * 4 + 2])
            }
        }
        var sum: Float = 0, squares: Float = 0, light: Float = 0, count: Float = 0
        // The center only, so hair and background don't count as detail or light.
        for y in 16..<(size - 8) {
            for x in 16..<(size - 16) {
                let i = y * size + x
                let edge = gray[i - 1] + gray[i + 1] + gray[i - size] + gray[i + size] - 4 * gray[i]
                sum += edge
                squares += edge * edge
                light += gray[i]
                count += 1
            }
        }
        let mean = sum / count
        return (squares / count - mean * mean, light / count / 255)
    }
}
