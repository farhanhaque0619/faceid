import AppKit
import GlanceCore
import QuartzCore

/// The screen feature the island grows out of.
struct IslandAnchor: Equatable {
    /// The camera housing's size, or the resting pill's.
    var size: CGSize
    var hasNotch: Bool

    static let pill = IslandAnchor(size: CGSize(width: 78, height: 22), hasNotch: false)

    init(size: CGSize, hasNotch: Bool) {
        self.size = size
        self.hasNotch = hasNotch
    }

    init(screen: NSScreen) {
        let inset = screen.safeAreaInsets.top
        guard inset > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
            self = .pill
            return
        }
        self.init(size: CGSize(width: screen.frame.width - left.width - right.width, height: inset), hasNotch: true)
    }
}

/// Alcove (https://tryalcove.com) draws its own, wider notch over the real one while
/// the Mac is locked. Measured from a screenshot of version 1.7.11: on a notch of
/// 220 x 38 points it is 294 x 38, with 6 point curves at the top.
enum Alcove {
    /// Added to the real notch's width, half on each side.
    static let extraWidth: CGFloat = 74
    static let flare: CGFloat = 6
    /// A little rounder than Alcove's own corners, so ours never show behind them.
    static let radius: CGFloat = 16
    /// How far the Minimal style reaches past Alcove's notch on each side.
    static let wing: CGFloat = 44
}

/// Every measurement for one state. Moving between states means moving between two of these.
struct IslandLayout: Equatable {
    var size: CGSize
    var radius: CGFloat
    /// Outward curve where the island meets the top of the screen. Notch only.
    var flare: CGFloat
    /// Distance from the top of the screen.
    var top: CGFloat
    /// Relative to the island's top center.
    var glyph: CGPoint
    var glyphScale: CGFloat
    var padlock: CGPoint
    var showsContent: Bool
    var showsPadlock: Bool
    var labelY: CGFloat
    var showsLabel: Bool

    static func make(_ phase: NotchPhase, anchor: IslandAnchor, style: NotchStyle, fit: NotchSize, labelWidth: CGFloat) -> IslandLayout {
        let closed = anchor.size, notch = anchor.hasNotch, hasLabel = labelWidth > 0
        let pillGap: CGFloat = 7
        let besideAlcove = notch && fit == .alcove, alcoveWidth = closed.width + Alcove.extraWidth
        if phase == .hidden || phase == .resting {
            return IslandLayout(
                // While locked, Alcove's notch is the resting shape. Otherwise the real one is.
                size: CGSize(width: besideAlcove && phase == .resting ? alcoveWidth : closed.width, height: closed.height),
                radius: besideAlcove ? Alcove.radius : notch ? 11 : closed.height / 2,
                flare: besideAlcove && phase == .resting ? Alcove.flare : 0,
                // A notchless pill slides out of sight; a notch simply is the notch.
                top: notch ? 0 : phase == .resting ? pillGap : -closed.height - 12,
                glyph: CGPoint(x: 0, y: closed.height / 2), glyphScale: 0.2, padlock: CGPoint(x: 0, y: closed.height / 2),
                showsContent: false, showsPadlock: false, labelY: closed.height / 2, showsLabel: false
            )
        }
        switch style {
        case .original:
            let glyphY = notch ? closed.height + 42 : 46, base = notch ? closed.height + 86 : 92
            return IslandLayout(
                size: CGSize(
                    width: max(besideAlcove ? alcoveWidth : notch ? closed.width + 24 : 132, labelWidth + 44), height: base + (hasLabel ? 24 : 0)
                ),
                radius: notch ? 34 : 36, flare: besideAlcove ? Alcove.flare : notch ? 12 : 0, top: notch ? 0 : pillGap,
                glyph: CGPoint(x: 0, y: glyphY), glyphScale: 1, padlock: CGPoint(x: 0, y: glyphY),
                showsContent: true, showsPadlock: false, labelY: base + 2, showsLabel: hasLabel
            )
        case .minimal:
            let height = notch ? closed.height + 3 : 34
            // Alcove covers its own width, so next to it everything moves out to the sides.
            let width = max(besideAlcove ? alcoveWidth + 2 * Alcove.wing : notch ? closed.width + 80 : 126, labelWidth + 40), side = width / 2 - 21
            return IslandLayout(
                size: CGSize(width: width, height: height + (hasLabel ? 24 : 0)),
                radius: notch ? 16 : 17, flare: notch ? 8 : 0, top: notch ? 0 : pillGap,
                glyph: CGPoint(x: -side, y: height / 2), glyphScale: 0.36, padlock: CGPoint(x: side, y: height / 2),
                // Alcove shows a padlock already.
                showsContent: true, showsPadlock: !besideAlcove, labelY: height + 8, showsLabel: hasLabel
            )
        }
    }
}

/// Draws the island. One fixed-size view; only layers inside it ever change.
final class IslandView: NSView {
    /// Room for the widest message and the tallest state.
    static let size = CGSize(width: 480, height: 200)

    private let island = CALayer(), body = CALayer()
    private let leftFlare = CAShapeLayer(), rightFlare = CAShapeLayer()
    private let glyph = Glyph(), padlock = Padlock(), label = CATextLayer()
    private static let flareUnit: CGFloat = 12
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    private(set) var phase = NotchPhase.hidden
    private(set) var layout = IslandLayout.make(.hidden, anchor: .pill, style: .original, fit: .standard, labelWidth: 0)
    var anchor = IslandAnchor.pill { didSet { if anchor != oldValue { snap() } } }
    var style = NotchStyle.original
    var fit = NotchSize.standard
    var onHover: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        // Top-left origin, so "down" is positive everywhere here.
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        island.frame = CGRect(origin: .zero, size: Self.size)
        root.addSublayer(island)
        body.backgroundColor = .black
        body.cornerCurve = .continuous
        body.masksToBounds = true
        // Anchored at its top edge, and with x = 0 kept in the middle of its bounds,
        // so resizing never moves what is inside.
        body.anchorPoint = CGPoint(x: 0.5, y: 0)
        island.addSublayer(body)

        for (flare, isLeft) in [(leftFlare, true), (rightFlare, false)] {
            let r = Self.flareUnit, path = CGMutablePath(), outer: CGFloat = isLeft ? 0 : r, inner: CGFloat = isLeft ? r : 0
            path.move(to: CGPoint(x: inner, y: 0))
            path.addLine(to: CGPoint(x: outer, y: 0))
            path.addQuadCurve(to: CGPoint(x: inner, y: r), control: CGPoint(x: inner, y: 0))
            path.closeSubpath()
            flare.path = path
            flare.fillColor = .black
            flare.bounds = CGRect(x: 0, y: 0, width: r, height: r)
            flare.anchorPoint = CGPoint(x: isLeft ? 1 : 0, y: 0)
            island.addSublayer(flare)
        }

        label.font = Self.font
        label.fontSize = Self.font.pointSize
        label.foregroundColor = CGColor(gray: 1, alpha: 0.92)
        label.alignmentMode = .center
        label.bounds = CGRect(x: 0, y: 0, width: Self.size.width - 20, height: 18)
        label.opacity = 0
        for layer in [glyph.layer, padlock.layer, label] { body.addSublayer(layer) }
        glyph.layer.opacity = 0
        padlock.layer.opacity = 0
        snap()

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Glance")
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        glyph.setScale(scale)
        padlock.setScale(scale)
        for part in [label, leftFlare, rightFlare] { part.contentsScale = scale }
    }

    // MARK: States

    private static func message(for phase: NotchPhase) -> String? {
        switch phase {
        case .awaitingLiveness: "Blink"
        case .failure(let message): message
        default: nil
        }
    }

    /// May be called at any moment, including mid-animation.
    func show(_ next: NotchPhase) {
        guard next != phase else { return }
        phase = next
        let message = Self.message(for: next)
        let width = message.map { ceil(($0 as NSString).size(withAttributes: [.font: Self.font]).width) } ?? 0
        let target = IslandLayout.make(next, anchor: anchor, style: style, fit: fit, labelWidth: min(width, Self.size.width - 70))
        if let message { Springs.set { label.string = message } }
        let isGrowing = target.size.width * target.size.height > layout.size.width * layout.size.height
        apply(target, shape: isGrowing ? .open : .close)
        glyph.show(next)
        padlock.setOpen(next == .success)
        if case .failure = next { Springs.shake(glyph.layer, amplitude: style == .minimal ? 5 : 10) }
        if next == .success, !Springs.reduceMotion {
            let pop = CAKeyframeAnimation()
            pop.keyPath = "transform.scale"
            pop.isAdditive = true
            pop.duration = 0.5
            pop.values = (0...60).map { i -> CGFloat in
                let t = CGFloat(i) / 60
                return 0.13 * target.glyphScale * sin(.pi * min(1, t * 1.35)) * (1 - t)
            }
            pop.preferredFrameRateRange = Springs.frameRate
            glyph.layer.add(pop, forKey: nil)
        }
        setAccessibilityLabel(message ?? accessibilityText(next))
    }

    /// A small swell under the pointer.
    func setHovered(_ hovered: Bool) {
        Springs.move(island, "transform.scale", to: hovered ? 1.05 : 1, .pop)
    }

    private func accessibilityText(_ phase: NotchPhase) -> String {
        switch phase {
        case .hidden, .resting: "Glance"
        case .looking: "Looking for your face"
        case .comparing: "Checking"
        case .awaitingLiveness: "Blink"
        case .unlocking: "Unlocking"
        case .success: "Recognized"
        case .failure(let message): message
        }
    }

    private func apply(_ next: IslandLayout, shape: Springs.Curve) {
        layout = next
        let middle = Self.size.width / 2
        Springs.move(body, boundsTo: CGRect(x: -next.size.width / 2, y: 0, width: next.size.width, height: next.size.height), shape)
        Springs.move(body, "cornerRadius", to: next.radius, shape)
        Springs.move(body, positionTo: CGPoint(x: middle, y: next.top), shape)
        // Same spring as the body, so the flares stay attached to its edges. The half
        // point of overlap hides the seam.
        for (flare, side) in [(leftFlare, -1.0), (rightFlare, 1.0)] {
            Springs.move(flare, positionTo: CGPoint(x: middle + side * (next.size.width / 2 - 0.5), y: next.top), shape)
            Springs.move(flare, "transform.scale", to: max(next.flare / Self.flareUnit, 0.001), shape)
        }
        Springs.move(glyph.layer, positionTo: next.glyph, shape)
        Springs.move(glyph.layer, "transform.scale", to: next.glyphScale, shape)
        Springs.move(glyph.layer, "opacity", to: next.showsContent ? 1 : 0, .content)
        Springs.move(padlock.layer, positionTo: next.padlock, shape)
        Springs.move(padlock.layer, "opacity", to: next.showsPadlock ? 1 : 0, .content)
        Springs.move(label, positionTo: CGPoint(x: 0, y: next.labelY), shape)
        Springs.move(label, "opacity", to: next.showsLabel ? 1 : 0, .content)
    }

    /// Jumps to the current phase's layout, for a change of display.
    private func snap() {
        let next = IslandLayout.make(phase, anchor: anchor, style: style, fit: fit, labelWidth: 0)
        layout = next
        let middle = Self.size.width / 2
        Springs.set {
            for layer in [body, leftFlare, rightFlare, glyph.layer, padlock.layer, label] { layer.removeAllAnimations() }
            body.bounds = CGRect(x: -next.size.width / 2, y: 0, width: next.size.width, height: next.size.height)
            body.position = CGPoint(x: middle, y: next.top)
            body.cornerRadius = next.radius
            body.maskedCorners = anchor.hasNotch
                ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            for (flare, side) in [(leftFlare, -1.0), (rightFlare, 1.0)] {
                flare.isHidden = !anchor.hasNotch
                flare.position = CGPoint(x: middle + side * (next.size.width / 2 - 0.5), y: next.top)
                flare.setValue(max(next.flare / Self.flareUnit, 0.001), forKeyPath: "transform.scale")
            }
            glyph.layer.position = next.glyph
            glyph.layer.setValue(next.glyphScale, forKeyPath: "transform.scale")
            padlock.layer.position = next.padlock
            label.position = CGPoint(x: 0, y: next.labelY)
        }
    }

    // MARK: Hover

    /// The island's own area plus a small margin, in view coordinates.
    var hoverArea: CGRect {
        CGRect(x: bounds.midX - layout.size.width / 2, y: layout.top, width: layout.size.width, height: layout.size.height).insetBy(dx: -6, dy: -6)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: hoverArea, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}
