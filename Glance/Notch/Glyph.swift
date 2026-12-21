import AppKit
import GlanceCore
import QuartzCore

/// Glance's little face: two eyes that look around while searching, blink to ask
/// for a blink, and turn into a checkmark. Drawn in a 64-point box around (0, 0).
final class Glyph {
    let layer = CALayer()
    private let track = CAShapeLayer(), arc = CAShapeLayer(), check = CAShapeLayer()
    private let face = CALayer(), mouth = CAShapeLayer()
    private let eyes = [CALayer(), CALayer()]

    private static let white = CGColor(gray: 1, alpha: 1)
    private static let green = CGColor(red: 0.30, green: 0.85, blue: 0.45, alpha: 1)
    private static let amber = CGColor(red: 1, green: 0.58, blue: 0.32, alpha: 1)

    private static func curve(_ bend: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -7, y: 9))
        path.addQuadCurve(to: CGPoint(x: 7, y: 9), control: CGPoint(x: 0, y: 9 + bend))
        return path
    }

    init() {
        let circle = CGMutablePath()
        // Starts at the top and runs clockwise on screen.
        circle.addArc(center: .zero, radius: 29, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
        for ring in [track, arc] {
            ring.path = circle
            ring.fillColor = nil
            ring.lineWidth = 3
            ring.lineCap = .round
            layer.addSublayer(ring)
        }
        track.strokeColor = CGColor(gray: 1, alpha: 0.16)
        arc.strokeColor = Self.white
        arc.strokeEnd = 0.26

        for (eye, x) in zip(eyes, [-9.0, 9.0]) {
            eye.bounds = CGRect(x: 0, y: 0, width: 7, height: 13)
            eye.position = CGPoint(x: x, y: -5)
            eye.cornerRadius = 3.5
            eye.backgroundColor = Self.white
            face.addSublayer(eye)
        }
        mouth.path = Self.curve(6)
        mouth.strokeColor = Self.white
        mouth.fillColor = nil
        mouth.lineWidth = 3
        mouth.lineCap = .round
        face.addSublayer(mouth)
        layer.addSublayer(face)

        let tick = CGMutablePath()
        tick.move(to: CGPoint(x: -11.5, y: 1))
        tick.addLine(to: CGPoint(x: -3.5, y: 9.5))
        tick.addLine(to: CGPoint(x: 12, y: -8.5))
        check.path = tick
        check.strokeColor = Self.white
        check.fillColor = nil
        check.lineWidth = 4.5
        check.lineCap = .round
        check.lineJoin = .round
        check.strokeEnd = 0
        check.opacity = 0
        layer.addSublayer(check)
    }

    func setScale(_ scale: CGFloat) {
        for part in [track, arc, mouth, check] + eyes { part.contentsScale = scale }
    }

    func show(_ phase: NotchPhase) {
        // Gaze and blinking belong to single states; everything else is a spring.
        if phase != .looking { Springs.endLoop(face, "position.x", key: "gaze") }
        if phase != .awaitingLiveness { for eye in eyes { Springs.endLoop(eye, "transform.scale.y", key: "blink") } }

        switch phase {
        case .hidden, .resting:
            Springs.endLoop(arc, "transform.rotation.z", key: "spin")
            set(arcLength: 0.26, color: Self.white)
            setFace(visible: true, mouth: 6)
            setCheck(drawn: false)
        case .looking:
            spin(period: 1.5)
            set(arcLength: 0.26, color: Self.white)
            setFace(visible: true, mouth: 6)
            setCheck(drawn: false)
            lookAround()
        case .comparing:
            spin(period: 1.5)
            set(arcLength: 0.55, color: Self.white)
            setFace(visible: true, mouth: 6)
            setCheck(drawn: false)
        case .awaitingLiveness:
            spin(period: 1.5)
            set(arcLength: 0.82, color: Self.white)
            setFace(visible: true, mouth: 6)
            setCheck(drawn: false)
            blink()
        case .unlocking:
            set(arcLength: 1, color: Self.white)
            setFace(visible: true, mouth: 9)
            setCheck(drawn: false)
        case .success:
            Springs.endLoop(arc, "transform.rotation.z", key: "spin")
            set(arcLength: 1, color: Self.green)
            setFace(visible: false, mouth: 9)
            setCheck(drawn: true)
        case .failure:
            Springs.endLoop(arc, "transform.rotation.z", key: "spin")
            set(arcLength: 1, color: Self.amber)
            setFace(visible: true, mouth: -5)
            setCheck(drawn: false)
        }
    }

    private func set(arcLength: CGFloat, color: CGColor) {
        Springs.move(arc, "strokeEnd", to: arcLength, .content)
        if arc.strokeColor != color { Springs.fade(arc, "strokeColor", to: color) }
        // Drop the track under a colored ring so the color stays clean at the edges.
        Springs.move(track, "opacity", to: color == Self.white ? 1 : 0, .content)
    }

    private func setFace(visible: Bool, mouth bend: CGFloat) {
        Springs.move(face, "opacity", to: visible ? 1 : 0, .content)
        Springs.move(face, "transform.scale", to: visible ? 1 : 0.5, .content)
        let path = Self.curve(bend)
        if mouth.path != path { Springs.fade(mouth, "path", to: path) }
    }

    private func setCheck(drawn: Bool) {
        Springs.move(check, "opacity", to: drawn ? 1 : 0, .content)
        // Starts as the face gives way, so the two never overlap.
        Springs.move(check, "strokeEnd", to: drawn ? 1 : 0, drawn ? .init(duration: 0.42, bounce: 0) : .content, delay: drawn ? 0.08 : 0)
    }

    private func spin(period: TimeInterval) {
        guard arc.animation(forKey: "spin") == nil else { return }
        let animation = CAKeyframeAnimation()
        animation.values = [0, CGFloat.pi * 2]
        animation.duration = period
        Springs.loop(arc, "transform.rotation.z", animation, key: "spin")
    }

    private func lookAround() {
        guard face.animation(forKey: "gaze") == nil else { return }
        let animation = CAKeyframeAnimation()
        animation.values = [0, -7, -7, 7, 7, 0]
        animation.keyTimes = [0, 0.14, 0.38, 0.56, 0.82, 1]
        animation.timingFunctions = (0..<5).map { _ in CAMediaTimingFunction(controlPoints: 0.45, 0, 0.15, 1) }
        animation.duration = 2.3
        Springs.loop(face, "position.x", animation, key: "gaze")
    }

    private func blink() {
        for eye in eyes where eye.animation(forKey: "blink") == nil {
            let animation = CAKeyframeAnimation()
            // Additive on a resting scale of 1.
            animation.values = [0, 0, -0.86, 0, 0]
            animation.keyTimes = [0, 0.36, 0.46, 0.60, 1]
            animation.timingFunctions = (0..<4).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
            animation.duration = 1.15
            Springs.loop(eye, "transform.scale.y", animation, key: "blink")
        }
    }
}

/// The small padlock on the other side of the Minimal style. Its shackle lifts on success.
final class Padlock {
    let layer = CALayer()
    private let shackle = CAShapeLayer(), body = CALayer()

    init() {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -4, y: 0))
        path.addLine(to: CGPoint(x: -4, y: -4))
        path.addArc(center: CGPoint(x: 0, y: -4), radius: 4, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: 4, y: 0))
        shackle.path = path
        shackle.strokeColor = CGColor(gray: 1, alpha: 0.9)
        shackle.fillColor = nil
        shackle.lineWidth = 1.8
        shackle.lineCap = .round
        layer.addSublayer(shackle)
        body.bounds = CGRect(x: 0, y: 0, width: 13, height: 9.5)
        body.position = CGPoint(x: 0, y: 4)
        body.cornerRadius = 2.6
        body.backgroundColor = CGColor(gray: 1, alpha: 0.9)
        layer.addSublayer(body)
    }

    func setScale(_ scale: CGFloat) { for part in [shackle, body] { part.contentsScale = scale } }

    func setOpen(_ open: Bool) {
        // Turned about its own axis, as a real shackle swings.
        Springs.move(shackle, "position.x", to: open ? 7 : 0, .pop)
        Springs.move(shackle, "position.y", to: open ? -2 : 0, .pop)
    }
}
