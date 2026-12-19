// The warm HDR border as a fill light is the Glance reference implementation's
// idea (https://github.com/jonnyoo/glance, MIT, (c) 2026 Jonathan Zhou).

import AppKit
import GlanceCore
import QuartzCore

/// Lights the edges of the screen so the camera can see a face in a dark room.
final class EdgeLightController {
    private var panel: OverlayPanel?
    private var removal: Task<Void, Never>?

    private static let fade: TimeInterval = 0.35

    /// Uses the display the camera most likely faces: the one with the menu bar.
    func show(brightness: Double, onLockScreen: Bool) {
        removal?.cancel()
        guard panel == nil, let screen = NSScreen.screens.first else { return }
        let view = EdgeLightView(size: screen.frame.size, brightness: brightness, headroom: screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        // Just below the notch island.
        let panel = OverlayPanel(size: screen.frame.size, level: Int(CGShieldingWindowLevel()), content: view)
        panel.setFrameOrigin(screen.frame.origin)
        panel.present(onLockScreen: onLockScreen)
        view.setLit(true, fade: Self.fade)
        self.panel = panel
    }

    func hide() {
        guard let panel, let view = panel.contentView as? EdgeLightView else { return }
        view.setLit(false, fade: Self.fade)
        removal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fade + 0.1))
            guard !Task.isCancelled else { return }
            panel.dismiss()
            self?.panel = nil
        }
    }

    func setOnLockScreen(_ locked: Bool) { panel?.setOnLockScreen(locked) }

    /// A few seconds of light, so the brightness slider can be judged.
    func preview(brightness: Double) {
        panel?.dismiss()
        panel = nil
        show(brightness: brightness, onLockScreen: false)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            self?.hide()
        }
    }
}

/// A soft frame of warm white. Drawn once into a bitmap; only its opacity animates.
final class EdgeLightView: NSView {
    private let glow = CALayer()

    init(size: CGSize, brightness: Double, headroom: CGFloat) {
        super.init(frame: CGRect(origin: .zero, size: size))
        let root = CALayer()
        layer = root
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        glow.frame = bounds
        glow.opacity = 0
        // On XDR displays, values above 1 are brighter than ordinary white.
        let boost = min(max(headroom, 1), 2.5)
        glow.contents = Self.render(size: size, level: CGFloat(brightness), boost: boost)
        if boost > 1 { if #available(macOS 26, *) { glow.preferredDynamicRange = .high } else { glow.wantsExtendedDynamicRangeContent = true } }
        root.addSublayer(glow)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func setLit(_ lit: Bool, fade: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = glow.presentation()?.opacity ?? glow.opacity
        animation.toValue = lit ? 1 : 0
        animation.duration = fade
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        Springs.set { glow.opacity = lit ? 1 : 0 }
        glow.add(animation, forKey: "fade")
    }

    /// A quarter of the screen's size is plenty for something this blurry.
    static func render(size: CGSize, level: CGFloat, boost: CGFloat) -> CGImage? {
        let width = Int(size.width / 4), height = Int(size.height / 4)
        guard width > 8, height > 8, let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ), let data = context.data else { return nil }
        let pixels = data.bindMemory(to: Float.self, capacity: width * height * 4)
        let reach = Float(min(width, height)) * 0.20, corner = reach * 1.3
        let warm: SIMD3<Float> = [1, 0.90, 0.76]
        let alphaScale = Float(0.35 + 0.65 * level), gain = Float(1 + (boost - 1) * level)
        for y in 0..<height {
            for x in 0..<width {
                // Distance inward from a rounded-rectangle edge.
                let dx = min(Float(x), Float(width - 1 - x)), dy = min(Float(y), Float(height - 1 - y))
                var depth = min(dx, dy)
                if dx < corner, dy < corner { depth = max(0, corner - ((corner - dx) * (corner - dx) + (corner - dy) * (corner - dy)).squareRoot()) }
                let t = min(1, depth / reach), falloff = (1 - t) * (1 - t) * (1 - t * 0.4)
                let alpha = falloff * alphaScale, i = (y * width + x) * 4
                for c in 0..<3 { pixels[i + c] = warm[c] * gain * alpha }
                pixels[i + 3] = alpha
            }
        }
        return context.makeImage()
    }
}
