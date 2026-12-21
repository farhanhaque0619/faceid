import AppKit
import GlanceCore
import QuartzCore
import SwiftUI

/// Draws the island on one display. The view never changes size; only layers inside it move.
///
/// Two parts lie on top of each other: the black shape with everything drawn in layers,
/// and the opened pages in SwiftUI. The pages are masked by a copy of the shape that
/// gets the same springs, so they always fit it.
final class IslandView: NSView {
    /// Room for the widest state, the tallest state, and some stretch.
    static let size = CGSize(width: 640, height: 260)

    private let canvas = FlippedView(), pages = PageHost()
    private let island = CALayer(), body = CALayer(), outline = CALayer()
    private let leftFlare = CAShapeLayer(), rightFlare = CAShapeLayer()
    private let glyph = Glyph(), padlock = Padlock(), label = CATextLayer()
    private var wings: WingsContent?
    private static let flareUnit: CGFloat = 12
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    private(set) var scene = IslandScene.hidden
    private(set) var layout = IslandLayout.make(.hidden, anchor: .pill)
    var anchor = IslandAnchor.pill { didSet { if anchor != oldValue { snap() } } }
    var style = NotchStyle.original
    var fit = NotchSize.standard
    var preferences = IslandPreferences() { didSet { if preferences.showsOutline != oldValue.showsOutline { outline.isHidden = !preferences.showsOutline } } }
    /// Builds an opened page.
    var makePage: ((IslandPage, PageMetrics) -> AnyView)?
    /// The date page without devices below the date. May change while it is open.
    var isDatePageCompact = false {
        didSet {
            guard isDatePageCompact != oldValue, scene == .page(.overview) else { return }
            let next = IslandLayout.make(scene, anchor: anchor, isCompact: isDatePageCompact)
            pages.setHeight(next.size.height)
            apply(next, shape: .open)
        }
    }
    private func isCompact(_ scene: IslandScene) -> Bool { isDatePageCompact && scene == .page(.overview) }
    /// Goes with the song in the scene.
    var cover: MediaCover?

    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onSwipe: ((SwipeTracker.Action) -> Void)?
    private var swipe = SwipeTracker()
    private(set) var isPointerInside = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        canvas.frame = CGRect(origin: .zero, size: Self.size)
        let root = CALayer()
        // Top-left origin, so "down" is positive everywhere here.
        root.isGeometryFlipped = true
        canvas.layer = root
        canvas.wantsLayer = true
        canvas.layerContentsRedrawPolicy = .never
        addSubview(canvas)
        pages.frame = canvas.frame
        addSubview(pages)

        island.frame = CGRect(origin: .zero, size: Self.size)
        // Pulling and hovering make it grow from the top edge.
        island.anchorPoint = CGPoint(x: 0.5, y: 0)
        island.position = CGPoint(x: Self.size.width / 2, y: 0)
        root.addSublayer(island)
        body.backgroundColor = .black
        body.masksToBounds = true
        outline.borderWidth = 1
        outline.borderColor = CGColor(gray: 1, alpha: 0.2)
        outline.isHidden = true
        for layer in shapes {
            layer.cornerCurve = .continuous
            // Anchored at the top edge, and with x = 0 kept in the middle of the bounds,
            // so resizing never moves what is inside.
            layer.anchorPoint = CGPoint(x: 0.5, y: 0)
        }
        island.addSublayer(body)
        island.addSublayer(outline)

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
        setAccessibilityRole(.group)
        setAccessibilityLabel("Glance")
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    /// Layers that all have the island's shape and move as one.
    private var shapes: [CALayer] { [body, outline, pages.shape] }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        glyph.setScale(scale)
        padlock.setScale(scale)
        for part in [label, leftFlare, rightFlare] { part.contentsScale = scale }
    }

    // MARK: States

    private static func message(for scene: IslandScene) -> String? {
        switch scene {
        case .scan(.awaitingLiveness): "Blink"
        case .scan(.failure(let message)): message
        default: nil
        }
    }

    private static func phase(of scene: IslandScene) -> NotchPhase { if case .scan(let phase) = scene { phase } else { .hidden } }

    /// May be called at any moment, including mid-animation.
    func show(_ next: IslandScene) {
        guard next != scene else { return }
        let old = scene
        scene = next
        let message = Self.message(for: next), phase = Self.phase(of: next)
        let width = message.map { ceil(($0 as NSString).size(withAttributes: [.font: Self.font]).width) } ?? 0
        if let message { Springs.set { label.string = message } }
        showWings(for: next)
        showPage(from: old, to: next)
        let target = IslandLayout.make(
            next, anchor: anchor, style: style, fit: fit, content: wings?.width ?? 0, label: min(width, Self.size.width - 70),
            isCompact: isCompact(next)
        )
        let isGrowing = target.size.width * target.size.height > layout.size.width * layout.size.height
        var curve = isGrowing ? Springs.Curve.open : .close
        if case .page = next, isGrowing { curve = .page }
        apply(target, shape: curve)

        if phase != Self.phase(of: old) {
            glyph.show(phase)
            padlock.setOpen(phase == .success)
            if case .failure = phase { Springs.shake(glyph.layer, amplitude: style == .minimal ? 5 : 10) }
            if phase == .success { popGlyph(scale: target.glyphScale) }
        }
        setAccessibilityLabel(Self.description(of: next))
    }

    private func popGlyph(scale: CGFloat) {
        guard !Springs.reduceMotion else { return }
        let pop = CAKeyframeAnimation()
        pop.keyPath = "transform.scale"
        pop.isAdditive = true
        pop.duration = 0.5
        pop.values = (0...60).map { i -> CGFloat in
            let t = CGFloat(i) / 60
            return 0.13 * scale * sin(.pi * min(1, t * 1.35)) * (1 - t)
        }
        pop.preferredFrameRateRange = Springs.frameRate
        glyph.layer.add(pop, forKey: nil)
    }

    private func showWings(for next: IslandScene) {
        let kind = WingsContent.kind(of: next)
        if let old = wings, old.kind != kind {
            wings = nil
            old.stop()
            if next == .page(.nowPlaying) {
                let metrics = PageMetrics(anchor: anchor), middle = PageMetrics.edge + metrics.square / 2
                old.growCover(to: CGPoint(x: middle - metrics.size.width / 2, y: metrics.top - metrics.square / 2), side: metrics.square)
            }
            Self.leave(old.layer)
        }
        guard !kind.isEmpty else { return }
        let isFirst = wings == nil, content = wings ?? WingsContent(scale: scale)
        func showMedia(_ glance: MediaGlance?, _ extras: IslandExtras, peeks: Bool) {
            content.show(glance, extras: extras, cover: cover, peeks: peeks, white: preferences.media.wave == .white, anchor: anchor, isFirst: isFirst)
        }
        switch next {
        case .level(let reading): content.show(reading, options: preferences[reading.kind], showsDevice: preferences.showsOutputDevice, anchor: anchor, isFirst: isFirst)
        case .notice(let notice): content.show(notice, anchor: anchor)
        case .media(let glance, let extras): showMedia(glance, extras, peeks: false)
        case .peek(let glance, let extras): showMedia(glance, extras, peeks: true)
        case .status(let extras): showMedia(nil, extras, peeks: false)
        default: break
        }
        guard isFirst else { return }
        wings = content
        Springs.set {
            content.layer.opacity = 0
            content.layer.setValue(0.8, forKeyPath: "transform.scale")
            content.layer.position = CGPoint(x: 0, y: 0)
            body.addSublayer(content.layer)
        }
        Springs.move(content.layer, "opacity", to: 1, .content)
        Springs.move(content.layer, "transform.scale", to: 1, .open)
        Springs.blur(content.layer, from: 8, to: 0)
    }

    private static func leave(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        Springs.move(layer, "opacity", to: 0, .init(duration: 0.16, bounce: 0))
        Springs.move(layer, "transform.scale", to: 0.85, .close)
        Springs.blur(layer, from: 0, to: 8, duration: 0.2)
        CATransaction.commit()
    }

    private func showPage(from old: IslandScene, to next: IslandScene) {
        guard case .page(let page) = next else { return pages.clear() }
        guard let view = makePage?(page, PageMetrics(anchor: anchor)) else { return }
        var direction: CGFloat = 0
        if case .page(let before) = old, let a = IslandPage.allCases.firstIndex(of: before), let b = IslandPage.allCases.firstIndex(of: page) {
            direction = b > a ? 1 : -1
        }
        let size = IslandLayout.make(next, anchor: anchor, isCompact: isCompact(next))
        pages.show(view, size: size.size, top: size.top, direction: direction)
    }

    /// There is no page further that way.
    func bump(_ step: Int) {
        for layer in [island, pages.layer].compactMap({ $0 }) { Springs.kick(layer, "position.x", by: CGFloat(-step) * 9) }
    }

    /// Answers a swipe to another song right away; the song itself takes a moment.
    func nudge(_ step: Int) {
        pages.nudge(step)
        wings?.nudge(step)
    }

    private static func description(of scene: IslandScene) -> String {
        switch scene {
        case .hidden, .idle, .scan(.hidden), .scan(.resting), .page: "Glance"
        case .level(let reading): "\(reading.kind == .sound ? "Volume" : reading.kind == .display ? "Brightness" : "Keyboard light") \(reading.percentage) percent"
        case .media(let glance, _), .peek(let glance, _): "\(glance.isPlaying ? "Playing" : "Paused"): \(glance.line)"
        case .status(let extras): [extras.isMuted ? "Microphone muted" : nil, extras.timer == nil ? nil : "Timer running"].compactMap { $0 }.joined(separator: ", ")
        case .notice(let notice): [notice.title, notice.detail].compactMap { $0 }.joined(separator: ", ")
        case .scan(.looking): "Looking for your face"
        case .scan(.comparing): "Checking"
        case .scan(.awaitingLiveness): "Blink"
        case .scan(.unlocking): "Unlocking"
        case .scan(.success): "Recognized"
        case .scan(.failure(let message)): message
        }
    }

    // MARK: Shape

    /// A small swell under the pointer.
    func setHovered(_ hovered: Bool) { Springs.move(island, "transform.scale", to: hovered ? 1.05 : 1, .pop) }

    /// The stretch at the end of a scale: the side the bar runs into gives way.
    func kick(by amount: CGFloat) {
        guard case .level = scene else { return }
        let stretch = abs(amount)
        for shape in shapes {
            Springs.kick(shape, "bounds.size.width", by: stretch)
            // What is inside stays where it is.
            if amount < 0 { Springs.kick(shape, "bounds.origin.x", by: -stretch) }
            Springs.kick(shape, "position.x", by: amount / 2)
        }
        Springs.kick(amount > 0 ? rightFlare : leftFlare, "position.x", by: amount)
        wings?.kick(by: amount)
    }

    private func bounds(of layout: IslandLayout, for shape: CALayer) -> CGRect {
        // The outline's top edge is kept above the screen.
        let extra: CGFloat = shape === outline && anchor.hasNotch ? 3 : 0
        return CGRect(x: -layout.size.width / 2, y: -extra, width: layout.size.width, height: layout.size.height + extra)
    }

    private func apply(_ next: IslandLayout, shape curve: Springs.Curve) {
        layout = next
        let middle = Self.size.width / 2
        for shape in shapes {
            let bounds = bounds(of: next, for: shape)
            Springs.move(shape, boundsTo: bounds, curve)
            Springs.move(shape, "cornerRadius", to: next.radius, curve)
            Springs.move(shape, positionTo: CGPoint(x: middle, y: next.top + bounds.minY), curve)
        }
        // Same spring as the body, so the flares stay attached to its edges. The half
        // point of overlap hides the seam.
        for (flare, side) in [(leftFlare, -1.0), (rightFlare, 1.0)] {
            Springs.move(flare, positionTo: CGPoint(x: middle + side * (next.size.width / 2 - 0.5), y: next.top), curve)
            Springs.move(flare, "transform.scale", to: max(next.flare / Self.flareUnit, 0.001), curve)
        }
        Springs.move(glyph.layer, positionTo: next.glyph, curve)
        Springs.move(glyph.layer, "transform.scale", to: next.glyphScale, curve)
        Springs.move(glyph.layer, "opacity", to: next.showsContent ? 1 : 0, .content)
        Springs.move(padlock.layer, positionTo: next.padlock, curve)
        Springs.move(padlock.layer, "opacity", to: next.showsPadlock ? 1 : 0, .content)
        Springs.move(label, positionTo: CGPoint(x: 0, y: next.labelY), curve)
        Springs.move(label, "opacity", to: next.showsLabel ? 1 : 0, .content)
        updateTrackingAreas()
    }

    /// Jumps to the current scene's layout, for a change of display.
    private func snap() {
        let next = IslandLayout.make(scene, anchor: anchor, style: style, fit: fit, content: wings?.width ?? 0, isCompact: isCompact(scene))
        layout = next
        let middle = Self.size.width / 2
        Springs.set {
            for layer in shapes + [leftFlare, rightFlare, glyph.layer, padlock.layer, label] { layer.removeAllAnimations() }
            for shape in shapes {
                let bounds = bounds(of: next, for: shape)
                shape.bounds = bounds
                shape.position = CGPoint(x: middle, y: next.top + bounds.minY)
                shape.cornerRadius = next.radius
                shape.maskedCorners = anchor.hasNotch
                    ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                    : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            }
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
        updateTrackingAreas()
    }

    // MARK: Pointer

    /// The island's own area plus a small margin, in view coordinates.
    private var hoverArea: CGRect {
        CGRect(x: bounds.midX - layout.size.width / 2, y: layout.top, width: layout.size.width, height: layout.size.height).insetBy(dx: -6, dy: -6)
    }

    /// Also called on every change of shape: the pointer may be inside now without having moved.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        guard let window, scene != .hidden else { return setInside(false) }
        let isInside = hoverArea.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if isInside { options.insert(.assumeInside) }
        addTrackingArea(NSTrackingArea(rect: hoverArea, options: options, owner: self))
        setInside(isInside)
    }

    private func setInside(_ inside: Bool) {
        guard inside != isPointerInside else { return }
        isPointerInside = inside
        onHover?(inside)
    }

    override func mouseEntered(with event: NSEvent) { setInside(true) }
    override func mouseExited(with event: NSEvent) { setInside(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func scrollWheel(with event: NSEvent) {
        // Only a trackpad reports phases. A mouse wheel isn't a swipe.
        switch event.phase {
        case .began, .mayBegin: swipe.begin()
        case .ended, .cancelled:
            swipe.end()
            pull(0)
            return
        case .changed: break
        default: return
        }
        // Undo "natural" scrolling, so that positive is where the fingers go.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        var isOpen = false, hasNotice = false, hasSong = false
        switch scene {
        case .page(let page): (isOpen, hasSong) = (true, page == .nowPlaying)
        case .media, .peek: (hasNotice, hasSong) = (true, true)
        case .status: break
        case .level, .notice: hasNotice = true
        case .idle: break
        case .hidden, .scan: return
        }
        let rules = preferences.swipeRules
        if let action = swipe.move(dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY * sign, isOpen: isOpen, hasNotice: hasNotice, hasSong: hasSong, rules: rules) {
            pull(0)
            onSwipe?(action)
        } else {
            pull(swipe.pull(isOpen: isOpen, rules: rules))
        }
    }

    /// What two fingers began has become something else.
    func cancelSwipe() {
        swipe.end()
        pull(0)
    }

    /// The closed island gives a little before it opens.
    private func pull(_ amount: Double) { Springs.move(island, "transform.scale", to: 1 + 0.06 * amount, .init(duration: 0.2, bounce: 0)) }
}

/// AppKit turns a view's layer over to match the view, so the view has to say which way is up.
private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Shows the opened pages, cut to the island's shape.
private final class PageHost: NSView {
    /// The mask. `IslandView` moves it together with the black shape.
    let shape = CALayer()
    private var current: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.backgroundColor = .black
        layer?.mask = shape
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    /// Without a page, everything goes to the island below.
    override func hitTest(_ point: NSPoint) -> NSView? { current == nil ? nil : super.hitTest(point) }

    func show(_ view: AnyView, size: CGSize, top: CGFloat, direction: CGFloat) {
        let host = FirstClickHost(rootView: view), old = current
        host.sizingOptions = []
        host.frame = CGRect(x: ((IslandView.size.width - size.width) / 2).rounded(), y: top, width: size.width, height: size.height)
        host.wantsLayer = true
        addSubview(host)
        host.layoutSubtreeIfNeeded()
        current = host
        if let old { leave(old, direction: -direction) }
        animate(host, from: Self.offset(direction, in: host), fading: 0, to: 1)
    }

    func setHeight(_ height: CGFloat) { current?.frame.size.height = height }

    /// Moves what is on the page, and not its edges.
    func nudge(_ step: Int) { if let layer = current?.layer { Springs.kick(layer, "position.x", by: CGFloat(-step) * 12) } }

    func clear() {
        guard let old = current else { return }
        current = nil
        leave(old, direction: 0)
    }

    private func leave(_ view: NSView, direction: CGFloat) {
        guard let layer = view.layer else { return view.removeFromSuperview() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { view.removeFromSuperview() }
        Springs.move(layer, "opacity", to: 0, .init(duration: 0.18, bounce: 0))
        Springs.blur(layer, from: 0, to: 10, duration: 0.2)
        if !Springs.reduceMotion {
            let motion = CABasicAnimation(keyPath: "transform")
            motion.toValue = Self.offset(direction, in: view)
            motion.duration = 0.3
            motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
            motion.preferredFrameRateRange = Springs.frameRate
            layer.add(motion, forKey: "leave")
        }
        CATransaction.commit()
    }

    private func animate(_ view: NSView, from start: CATransform3D, fading: CGFloat, to opacity: CGFloat) {
        guard let layer = view.layer else { return }
        Springs.set { layer.opacity = Float(fading) }
        Springs.move(layer, "opacity", to: opacity, .content)
        Springs.blur(layer, from: 12, to: 0, duration: 0.3)
        guard !Springs.reduceMotion else { return }
        let motion = CASpringAnimation(perceptualDuration: Springs.Curve.page.duration, bounce: 0.2)
        motion.keyPath = "transform"
        motion.fromValue = start
        motion.toValue = CATransform3DIdentity
        motion.duration = motion.settlingDuration
        motion.fillMode = .backwards
        motion.preferredFrameRateRange = Springs.frameRate
        layer.add(motion, forKey: "enter")
    }

    /// Sideways for turning pages; otherwise smaller, seen from the middle of the top edge.
    private static func offset(_ direction: CGFloat, in view: NSView) -> CATransform3D {
        if direction != 0 { return CATransform3DMakeTranslation(direction * 70, 0, 0) }
        let shrink: CGFloat = 0.8, middle = view.bounds.width * (view.layer.map { 0.5 - $0.anchorPoint.x } ?? 0)
        // In a flipped view the layer's origin is at the top.
        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(middle, 0, 0), shrink, shrink, 1), -middle, 0, 0)
    }
}

/// Glance is never the active app, so the first click has to count.
private final class FirstClickHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The island's menu, also over an opened page.
    override func menu(for event: NSEvent) -> NSMenu? {
        var view = superview
        while let current = view {
            if let menu = current.menu { return menu }
            view = current.superview
        }
        return super.menu(for: event)
    }
}
