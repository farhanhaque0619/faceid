import CoreGraphics
import GlanceCore
import Vision

/// The most prominent face in a frame. Points are pixels, top-left origin.
nonisolated struct DetectedFace: Sendable {
    let box: CGRect
    /// 0...1, top-left origin.
    let normalizedBox: CGRect
    let faceCount: Int
    /// Radians as Vision reports them: +yaw is a turn to the person's left, which
    /// moves the nose toward image-right; +pitch is looking down.
    let yaw: CGFloat?
    let pitch: CGFloat?
    let roll: CGFloat?
    let quality: Float
    let points: [LandmarkRegion: [CGPoint]]
    /// Jawline from ear to ear.
    let contour: [CGPoint]
    /// Image-left eye first; Vision's own left/right are the person's.
    let eyes: (CGPoint, CGPoint)?

    var interocular: CGFloat { eyes.map { hypot($1.x - $0.x, $1.y - $0.y) } ?? 0 }
    var eyeLineAngle: CGFloat { eyes.map { atan2($1.y - $0.y, $1.x - $0.x) } ?? 0 }
}

nonisolated enum FaceDetector {
    /// Runs each request once, with a made-up face box, so that Vision loads its networks.
    static func warmUp(_ handler: VNImageRequestHandler, imageSize: CGSize, measuresQuality: Bool) {
        try? handler.perform([VNDetectFaceRectanglesRequest()])
        let somewhere = VNFaceObservation(boundingBox: CGRect(x: 0.35, y: 0.25, width: 0.3, height: 0.5))
        let landmarks = VNDetectFaceLandmarksRequest(), quality = VNDetectFaceCaptureQualityRequest()
        landmarks.inputFaceObservations = [somewhere]
        quality.inputFaceObservations = [somewhere]
        try? handler.perform(measuresQuality ? [landmarks, quality] : [landmarks])
    }

    static func detect(_ handler: VNImageRequestHandler, imageSize: CGSize, measuresQuality: Bool = true) throws -> DetectedFace? {
        let rectangles = VNDetectFaceRectanglesRequest()
        try handler.perform([rectangles])
        let found = rectangles.results ?? []
        // Nearest face only. Someone in the background can neither unlock nor interfere.
        guard let main = found.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return nil }

        let landmarks = VNDetectFaceLandmarksRequest(), quality = VNDetectFaceCaptureQualityRequest()
        landmarks.inputFaceObservations = [main]
        quality.inputFaceObservations = [main]
        try handler.perform(measuresQuality ? [landmarks, quality] : [landmarks])

        let box = main.boundingBox
        let flipped = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        let regions = landmarks.results?.first?.landmarks
        func pixels(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint]? {
            guard let points = region?.pointsInImage(imageSize: imageSize), !points.isEmpty else { return nil }
            return points.map { CGPoint(x: $0.x, y: imageSize.height - $0.y) }
        }
        var points: [LandmarkRegion: [CGPoint]] = [:]
        points[.leftEye] = pixels(regions?.leftEye)
        points[.rightEye] = pixels(regions?.rightEye)
        points[.leftBrow] = pixels(regions?.leftEyebrow)
        points[.rightBrow] = pixels(regions?.rightEyebrow)
        points[.nose] = pixels(regions?.nose)
        points[.noseCrest] = pixels(regions?.noseCrest)
        points[.outerLips] = pixels(regions?.outerLips)

        // Pupils sit on the eye's true center even when the lids are uneven.
        let a = pixels(regions?.leftPupil)?.first ?? points[.leftEye].flatMap(LandmarkMath.centroid)
        let b = pixels(regions?.rightPupil)?.first ?? points[.rightEye].flatMap(LandmarkMath.centroid)
        let eyes = a.flatMap { a in b.map { b in a.x <= b.x ? (a, b) : (b, a) } }

        return DetectedFace(
            box: CGRect(
                x: flipped.minX * imageSize.width, y: flipped.minY * imageSize.height,
                width: flipped.width * imageSize.width, height: flipped.height * imageSize.height
            ),
            normalizedBox: flipped, faceCount: found.count,
            yaw: main.yaw.map { CGFloat(truncating: $0) }, pitch: main.pitch.map { CGFloat(truncating: $0) },
            roll: main.roll.map { CGFloat(truncating: $0) },
            quality: quality.results?.first?.faceCaptureQuality ?? 0, points: points,
            contour: pixels(regions?.faceContour) ?? [], eyes: eyes
        )
    }

    /// Device-like outlines. Limits follow the reference implementation: portrait
    /// phone (0.35) to square, tolerant of a phone held at an angle.
    static func outlines(_ handler: VNImageRequestHandler, imageSize: CGSize) -> [DeviceOutline] {
        let request = VNDetectRectanglesRequest()
        request.minimumConfidence = 0.6
        request.minimumSize = 0.15
        request.maximumObservations = 4
        request.minimumAspectRatio = 0.35
        request.maximumAspectRatio = 1
        request.quadratureTolerance = 30
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { found in
            DeviceOutline(corners: [found.topLeft, found.topRight, found.bottomRight, found.bottomLeft].map {
                CGPoint(x: $0.x * imageSize.width, y: (1 - $0.y) * imageSize.height)
            })
        }
    }
}
