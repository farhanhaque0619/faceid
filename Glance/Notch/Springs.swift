import AppKit
import QuartzCore

/// Additive spring animations, the same technique UIKit uses for interruptible
/// motion.
///
/// Each change sets the final value at once and adds a spring from the old value
/// to zero *on top*. Earlier springs keep running underneath, so a change of plan
/// mid-flight carries the current position and velocity along: nothing snaps and
/// nothing needs to be cancelled. The render server runs these by itself at the
/// display's full rate. The app's main thread isn't involved in any frame.
enum Springs {
    struct Curve {
        var duration: TimeInterval
        var bounce: CGFloat

        /// Growing: a little life. Shrinking: settles without overshoot, so the
        /// island never dips inside the real notch.
        static let open = Curve(duration: 0.42, bounce: 0.24)
        static let close = Curve(duration: 0.40, bounce: 0)
        static let content = Curve(duration: 0.38, bounce: 0.12)
        static let pop = Curve(duration: 0.34, bounce: 0.38)
        /// Opening a page: goes about 8% too far, then settles.
        static let page = Curve(duration: 0.44, bounce: 0.36)
    }

    /// 120 Hz on ProMotion displays; capped at the display's own rate elsewhere.
    static let frameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func move(_ layer: CALayer, _ keyPath: String, to value: CGFloat, _ curve: Curve, delay: TimeInterval = 0) {
        let old = (layer.value(forKeyPath: keyPath) as? NSNumber)?.doubleValue ?? 0
        guard old != Double(value) else { return }
        if bounded.contains(keyPath) { return retarget(layer, keyPath, to: value, curve, delay) }
        set { layer.setValue(value, forKeyPath: keyPath) }
        add(to: layer, keyPath, from: old - Double(value), to: 0.0, curve, delay)
    }

    /// Core Animation clamps these to 0...1 while it adds animations up, so a
    /// reversal built from additive springs would flicker. They continue from the
    /// value on screen instead; a change of speed isn't noticeable in a fade.
    private static let bounded: Set<String> = ["opacity", "strokeEnd"]

    private static func retarget(_ layer: CALayer, _ keyPath: String, to value: CGFloat, _ curve: Curve, _ delay: TimeInterval) {
        let current = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        set { layer.setValue(value, forKeyPath: keyPath) }
        let animation = CASpringAnimation(perceptualDuration: curve.duration, bounce: 0)
        animation.keyPath = keyPath
        animation.fromValue = current
        animation.toValue = value
        play(animation, on: layer, key: "retarget." + keyPath, delay)
    }

    static func move(_ layer: CALayer, boundsTo value: CGRect, _ curve: Curve) {
        let old = layer.bounds
        guard old != value else { return }
        set { layer.bounds = value }
        // Separate numbers, not one CGRect: Core Animation drops the sign of a
        // rectangle's size, so growing would play as shrinking.
        for (keyPath, change) in [
            ("bounds.origin.x", old.minX - value.minX), ("bounds.origin.y", old.minY - value.minY),
            ("bounds.size.width", old.width - value.width), ("bounds.size.height", old.height - value.height),
        ] where change != 0 { add(to: layer, keyPath, from: change, to: 0.0, curve, 0) }
    }

    static func move(_ layer: CALayer, positionTo value: CGPoint, _ curve: Curve) {
        let old = layer.position
        guard old != value else { return }
        set { layer.position = value }
        add(to: layer, "position", from: NSValue(point: CGPoint(x: old.x - value.x, y: old.y - value.y)), to: NSValue(point: .zero), curve, 0)
    }

    /// For colors and paths, which can't be added together: retargets from
    /// whatever is on screen right now.
    static func fade(_ layer: CALayer, _ keyPath: String, to value: Any, duration: TimeInterval = 0.22) {
        let current = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        set { layer.setValue(value, forKeyPath: keyPath) }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = current
        animation.toValue = value
        animation.duration = duration
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.preferredFrameRateRange = frameRate
        layer.add(animation, forKey: "fade." + keyPath)
    }

    /// Repeats until `endLoop`. Additive, so it rides on top of any spring.
    static func loop(_ layer: CALayer, _ keyPath: String, _ animation: CAKeyframeAnimation, key: String) {
        guard !reduceMotion else { return }
        animation.keyPath = keyPath
        animation.isAdditive = true
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = frameRate
        layer.add(animation, forKey: key)
    }

    /// Takes a loop away without a jump: its current offset becomes a spring back to rest.
    static func endLoop(_ layer: CALayer, _ keyPath: String, key: String, _ curve: Curve = .content) {
        guard layer.animation(forKey: key) != nil else { return }
        let shown = (layer.presentation()?.value(forKeyPath: keyPath) as? NSNumber)?.doubleValue
        let rest = (layer.value(forKeyPath: keyPath) as? NSNumber)?.doubleValue ?? 0
        layer.removeAnimation(forKey: key)
        if let shown, abs(shown - rest) > 0.001 { add(to: layer, keyPath, from: shown - rest, to: 0.0, curve, 0) }
    }

    /// A decaying side-to-side shake, sampled finely from the real curve.
    static func shake(_ layer: CALayer, amplitude: CGFloat) {
        guard !reduceMotion else { return }
        let animation = CAKeyframeAnimation(keyPath: "position.x")
        animation.duration = 0.55
        animation.values = (0...66).map { i -> CGFloat in
            let t = CGFloat(i) / 66
            return amplitude * exp(-4.2 * t) * sin(t * 2 * .pi * 3.5) * (1 - t)
        }
        animation.isAdditive = true
        animation.preferredFrameRateRange = frameRate
        layer.add(animation, forKey: nil)
    }

    /// A push that springs back, for pressing a key at the end of its scale. Additive,
    /// so holding the key stretches further and letting go releases everything.
    static func kick(_ layer: CALayer, _ keyPath: String, by amount: CGFloat) {
        guard !reduceMotion, amount != 0 else { return }
        let animation = CAKeyframeAnimation(keyPath: keyPath), peak = 0.085, length = 0.62
        animation.duration = length
        animation.values = (0...74).map { i -> CGFloat in
            let t = Double(i) / 74 * length
            return amount * CGFloat(t / peak * exp(1 - t / peak) * (1 - t / length))
        }
        animation.isAdditive = true
        animation.preferredFrameRateRange = frameRate
        layer.add(animation, forKey: nil)
    }

    /// Content coming into focus or going out of it. The blur is drawn by the window
    /// server through a private filter type; without it, things just fade.
    static func blur(_ layer: CALayer, from: CGFloat, to: CGFloat, duration: TimeInterval = 0.28) {
        guard !reduceMotion, let type = NSClassFromString("CAFilter") as? NSObject.Type,
              let filter = type.perform(NSSelectorFromString("filterWithType:"), with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else { return }
        filter.setValue("focus", forKey: "name")
        filter.setValue(to, forKey: "inputRadius")
        set { layer.filters = [filter] }
        let animation = CABasicAnimation(keyPath: "filters.focus.inputRadius")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.preferredFrameRateRange = frameRate
        CATransaction.begin()
        // A filter costs a little even at radius 0, so it goes as soon as it has done its work.
        CATransaction.setCompletionBlock { if to == 0, layer.filters?.first as? NSObject === filter { set { layer.filters = nil } } }
        layer.add(animation, forKey: "blur")
        CATransaction.commit()
    }

    static func set(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private static func add(to layer: CALayer, _ keyPath: String, from: Any, to: Any, _ curve: Curve, _ delay: TimeInterval) {
        // With Reduce Motion on, things still fade but no longer travel.
        guard !reduceMotion else { return }
        let animation = CASpringAnimation(perceptualDuration: curve.duration, bounce: curve.bounce)
        animation.keyPath = keyPath
        animation.fromValue = from
        animation.toValue = to
        animation.isAdditive = true
        play(animation, on: layer, key: nil, delay)
    }

    private static func play(_ animation: CASpringAnimation, on layer: CALayer, key: String?, _ delay: TimeInterval) {
        animation.duration = animation.settlingDuration
        animation.preferredFrameRateRange = frameRate
        // Holds the start value until the animation runs. Otherwise the first frame can
        // be one where the layer is already at its end.
        animation.fillMode = .backwards
        if delay > 0 { animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay }
        layer.add(animation, forKey: key)
    }
}
