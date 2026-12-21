import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// A cover turned into soft light: the whole picture out of focus, and three glowing
/// patches of its colors that drift over it.
nonisolated struct BackdropArt: @unchecked Sendable {
    let base: CGImage
    let patches: [CGImage]
    /// How much to darken it, so that white text stays readable on a white cover.
    let dimming: Double

    private static let side: CGFloat = 256
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Small pictures with more than 8 bits, because they are drawn very large.
    @concurrent static func make(from cover: CGImage) async -> BackdropArt? {
        let frame = CGRect(x: 0, y: 0, width: side, height: side)
        let source = CIImage(cgImage: cover)
        let small = source.transformed(by: CGAffineTransform(scaleX: side / source.extent.width, y: side / source.extent.height))
        let brightness = brightness(of: small), vivid = CIFilter.colorControls()
        vivid.inputImage = small
        // Pale covers have little color, so it takes more to make them glow.
        vivid.saturation = Float(1.6 + max(0, brightness - 0.45) * 3.2)
        vivid.contrast = 1.05
        guard let colors = vivid.outputImage?.clampedToExtent() else { return nil }
        func render(_ image: CIImage) -> CGImage? {
            context.createCGImage(image, from: frame, format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB))
        }
        func blurred(_ image: CIImage, _ radius: Float) -> CIImage {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = image
            blur.radius = radius
            return blur.outputImage?.cropped(to: frame) ?? image.cropped(to: frame)
        }
        let fade = CIFilter.radialGradient()
        fade.center = CGPoint(x: side / 2, y: side / 2)
        fade.radius0 = Float(side * 0.03)
        fade.radius1 = Float(side * 0.36)
        fade.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        fade.color1 = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        // Softened once more, or the edge of a patch would show as a line.
        let mask = fade.outputImage.map { blurred($0.clampedToExtent(), Float(side * 0.045)) }
        // Three different parts of the picture, each blown up to a patch.
        let patches = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: side * 0.4), CGPoint(x: side * 0.3, y: side)].compactMap { corner -> CGImage? in
            let zoomed = colors.transformed(by: CGAffineTransform(translationX: corner.x, y: corner.y).scaledBy(x: 2, y: 2).translatedBy(x: -corner.x, y: -corner.y))
            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = blurred(zoomed.clampedToExtent(), Float(side * 0.17))
            blend.maskImage = mask
            blend.backgroundImage = CIImage.empty()
            return blend.outputImage.flatMap(render)
        }
        guard let base = render(blurred(colors, Float(side * 0.2))) else { return nil }
        return BackdropArt(base: base, patches: patches, dimming: dimming(for: brightness))
    }

    static func dimming(for brightness: Double) -> Double { min(max(1 - 0.38 / max(brightness, 0.05), 0.18), 0.66) }

    private static func brightness(of image: CIImage) -> Double {
        let average = CIFilter.areaAverage()
        average.inputImage = image
        average.extent = image.extent
        guard let output = average.outputImage else { return 0.5 }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: output.extent.minX, y: output.extent.minY, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255
    }
}

/// The moving background of the full-screen player. The window server moves the
/// patches; the app draws nothing. They are so slow and soft that 30 frames a second
/// look the same as 120, at a quarter of the work.
final class BackdropView: NSView {
    private var scene: CALayer?
    private let shade = CAGradientLayer()
    private var art: BackdropArt?

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
        shade.colors = [CGColor(gray: 0, alpha: 0.35), CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.4)]
        shade.locations = [0, 0.4, 1]
        shade.zPosition = 10
        layer?.addSublayer(shade)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard shade.frame != bounds else { return }
        Springs.set { shade.frame = bounds }
        if let art { show(art, fades: false) }
    }

    func show(_ art: BackdropArt, fades: Bool = true) {
        self.art = art
        guard bounds.width > 0, let layer else { return }
        let old = scene, new = CALayer(), long = max(bounds.width, bounds.height)
        new.frame = bounds
        let base = CALayer()
        base.contents = art.base
        base.contentsGravity = .resizeAspectFill
        base.frame = bounds.insetBy(dx: -long * 0.08, dy: -long * 0.08)
        new.addSublayer(base)
        let paths: [(center: CGPoint, reach: CGSize, size: CGFloat, time: Double)] = [
            (CGPoint(x: 0.22, y: 0.3), CGSize(width: 0.2, height: 0.22), 0.95, 41), (CGPoint(x: 0.8, y: 0.35), CGSize(width: 0.18, height: 0.26), 0.85, 53),
            (CGPoint(x: 0.5, y: 0.85), CGSize(width: 0.3, height: 0.14), 1.0, 67),
        ]
        for (i, (patch, path)) in zip(art.patches, paths).enumerated() {
            let glow = CALayer()
            glow.contents = patch
            glow.bounds = CGRect(x: 0, y: 0, width: long * path.size, height: long * path.size)
            glow.position = CGPoint(x: bounds.width * path.center.x, y: bounds.height * path.center.y)
            glow.opacity = 0.9
            new.addSublayer(glow)
            guard !Springs.reduceMotion else { continue }
            let round = CGPath(ellipseIn: CGRect(
                x: glow.position.x - bounds.width * path.reach.width, y: glow.position.y - bounds.height * path.reach.height,
                width: 2 * bounds.width * path.reach.width, height: 2 * bounds.height * path.reach.height
            ), transform: nil)
            let drift = CAKeyframeAnimation(keyPath: "position"), turn = CABasicAnimation(keyPath: "transform.rotation.z")
            drift.path = round
            drift.calculationMode = .cubicPaced
            drift.duration = path.time
            drift.speed = i == 1 ? -1 : 1
            turn.byValue = (i == 1 ? -2 : 2) * CGFloat.pi
            turn.duration = path.time * 1.7
            for motion in [drift, turn] as [CAAnimation] {
                motion.repeatCount = .infinity
                motion.timeOffset = path.time * 0.3 * Double(i + 1)
                motion.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                glow.add(motion, forKey: motion === drift ? "drift" : "turn")
            }
        }
        let dim = CALayer()
        dim.frame = bounds
        dim.backgroundColor = CGColor(gray: 0, alpha: art.dimming)
        new.addSublayer(dim)
        Springs.set {
            layer.addSublayer(new)
            scene = new
        }
        guard fades, old != nil else { return old?.removeFromSuperlayer() ?? () }
        CATransaction.begin()
        CATransaction.setCompletionBlock { old?.removeFromSuperlayer() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 1.1
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        new.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}

struct Backdrop: NSViewRepresentable {
    let art: BackdropArt?

    final class Coordinator { var shown: CGImage? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> BackdropView { BackdropView() }
    func updateNSView(_ view: BackdropView, context: Context) {
        guard let art, art.base !== context.coordinator.shown else { return }
        context.coordinator.shown = art.base
        view.show(art)
    }
}
