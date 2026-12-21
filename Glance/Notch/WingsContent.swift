import AppKit
import GlanceCore
import QuartzCore

/// What a level, a notice or a song draws on either side of the notch: a symbol and a word,
/// or the cover, on the left; a bar, a value or the waveform on the right.
final class WingsContent {
    let layer = CALayer()
    /// The island's width for what is shown now.
    private(set) var width: CGFloat = 0
    /// Two of the same kind turn into each other. Different ones cross over.
    private(set) var kind: String = ""

    private let icon = CALayer(), label = CATextLayer(), value = CATextLayer(), track = CALayer(), fill = CALayer()
    private let cover = CALayer(), wave = Waveform(count: 5, width: 2.25, gap: 1.75, height: 13)
    private let name = MarqueeLayer(font: .systemFont(ofSize: 12.5, weight: .medium), color: CGColor(gray: 1, alpha: 0.92))
    private var coverName: String?
    /// Over the cover while the song is paused.
    private let shade = CALayer()
    private let ring = RingLayer(width: 3), count = CATextLayer()
    private let model = CALayer(), microphone = CALayer()
    private var counting: CountdownTimer?
    private var ticker: Timer?
    private let scale: CGFloat
    private static let microphoneSpace: CGFloat = 18
    private static let barSize = CGSize(width: 76, height: 5)
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let digits = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)

    init(scale: CGFloat) {
        self.scale = scale
        for (text, font) in [(label, Self.font), (value, Self.digits), (count, Self.digits)] {
            text.font = font
            text.fontSize = font.pointSize
            text.foregroundColor = CGColor(gray: 1, alpha: 0.95)
            text.contentsScale = scale
        }
        for bar in [track, fill] {
            bar.anchorPoint = CGPoint(x: 0, y: 0.5)
            bar.cornerRadius = Self.barSize.height / 2
        }
        track.backgroundColor = CGColor(gray: 1, alpha: 0.22)
        track.bounds = CGRect(origin: .zero, size: Self.barSize)
        fill.shadowOffset = .zero
        fill.shadowRadius = 5
        for part in [icon, label, value, track, fill] { layer.addSublayer(part) }
        cover.cornerCurve = .continuous
        shade.backgroundColor = .black
        shade.opacity = 0
        cover.addSublayer(shade)
        cover.masksToBounds = true
        cover.contentsGravity = .resizeAspectFill
        cover.backgroundColor = CGColor(gray: 1, alpha: 0.14)
        name.layer.opacity = 0
    }

    static func kind(of scene: IslandScene) -> String {
        switch scene {
        case .level(let reading): "level.\(reading.kind.rawValue)"
        case .notice(let notice): "notice.\(notice.kind.rawValue)"
        // The same parts with one line more or less, so they turn into each other.
        case .media, .peek, .status: "media"
        default: ""
        }
    }

    // MARK: Level

    func show(_ reading: LevelReading, options: IslandPreferences.Level, showsDevice: Bool, anchor: IslandAnchor, isFirst: Bool) {
        kind = Self.kind(of: .level(reading))
        let title: String, name: String, variable: Double?
        switch reading.kind {
        case .sound:
            title = "Volume"
            let showsOutput = showsDevice && reading.symbol != nil && !reading.isMuted
            name = reading.isMuted || reading.value == 0 ? "speaker.slash.fill" : showsOutput ? reading.symbol ?? "" : "speaker.wave.3.fill"
            variable = showsOutput ? nil : reading.value
        case .display: (title, name, variable) = ("Brightness", reading.value < 0.35 ? "sun.min.fill" : "sun.max.fill", nil)
        case .keyboard: (title, name, variable) = ("Keyboard", reading.value < 0.35 ? "light.min" : "light.max", nil)
        }
        let labelWidth = options.hidesLabel ? 0 : Self.width(of: title, Self.font)
        let valueWidth: CGFloat = options.showsPercentage ? 38 : 0
        let left = 14 + 22 + (labelWidth > 0 ? 7 + labelWidth : 0) + 10, right = 12 + Self.barSize.width + (valueWidth > 0 ? 4 + valueWidth : 0) + 16
        let middle = measure(left: left, right: right, anchor: anchor), edge = width / 2

        Springs.set {
            place(icon, Symbols.image(name, size: 14, color: .white, variable: variable, scale: scale), center: CGPoint(x: -edge + 14 + 11, y: middle))
            label.isHidden = options.hidesLabel
            place(label, title, Self.font, x: -edge + 14 + 22 + 7, middle: middle)
            value.isHidden = !options.showsPercentage
            let percent = "\(reading.percentage)%"
            place(value, percent, Self.digits, x: edge - 14 - Self.width(of: percent, Self.digits), middle: middle)
            track.isHidden = false
            fill.isHidden = false
            let x = edge - 16 - (valueWidth > 0 ? valueWidth + 4 : 0) - Self.barSize.width
            track.position = CGPoint(x: x, y: middle)
            fill.position = track.position
        }
        let color = Self.color(options.style, reading)
        let glows = [.glow, .decibel].contains(options.style) && reading.shown > 0
        let length = reading.shown == 0 ? 0 : max(Self.barSize.height, Self.barSize.width * reading.shown)
        let bounds = CGRect(x: 0, y: 0, width: length, height: Self.barSize.height)
        if isFirst || options.speed == .instant {
            Springs.set {
                fill.bounds = bounds
                fill.backgroundColor = color
                fill.shadowColor = color
                fill.shadowOpacity = glows ? 0.9 : 0
            }
        } else {
            let curve = options.speed == .fast ? Springs.Curve(duration: 0.16, bounce: 0) : Springs.Curve(duration: 0.34, bounce: 0.1)
            Springs.move(fill, boundsTo: bounds, curve)
            Springs.fade(fill, "backgroundColor", to: color, duration: 0.16)
            Springs.fade(fill, "shadowColor", to: color, duration: 0.16)
            Springs.move(fill, "shadowOpacity", to: glows ? 0.9 : 0, curve)
        }
    }

    /// The bar stretches with the island and lights up for a moment.
    func kick(by amount: CGFloat) {
        for bar in [track, fill] where bar === track || amount > 0 { Springs.kick(bar, "bounds.size.width", by: abs(amount) * 0.7) }
        if amount < 0 {
            for part in [icon, label] { Springs.kick(part, "position.x", by: amount * 0.6) }
            for bar in [track, fill] { Springs.kick(bar, "position.x", by: amount * 0.7) }
        }
        let lit = amount > 0 ? fill : track
        guard !Springs.reduceMotion else { return }
        let flash = CAKeyframeAnimation(keyPath: "shadowOpacity")
        flash.values = [lit.presentation()?.shadowOpacity ?? lit.shadowOpacity, 1, lit.shadowOpacity]
        flash.keyTimes = [0, 0.2, 1]
        flash.duration = 0.5
        if lit === track {
            track.shadowColor = .white
            track.shadowOffset = .zero
            track.shadowRadius = 5
        }
        lit.add(flash, forKey: "flash")
    }

    static func color(_ style: IslandPreferences.BarStyle, _ reading: LevelReading) -> CGColor {
        switch style {
        case .white, .glow: CGColor(gray: 1, alpha: 1)
        case .accent: NSColor.controlAccentColor.usingColorSpace(.sRGB)?.cgColor ?? CGColor(gray: 1, alpha: 1)
        case .decibel: NSColor(hue: LevelReading.decibelHue(reading.shown), saturation: 0.78, brightness: 0.95, alpha: 1).cgColor
        }
    }

    // MARK: Notice

    func show(_ notice: IslandNotice, anchor: IslandAnchor) {
        kind = Self.kind(of: .notice(notice))
        let tint: NSColor = switch notice.tint {
        case .plain: .white
        case .green: .systemGreen
        case .yellow: .systemYellow
        case .orange: .systemOrange
        case .red: .systemRed
        }
        if let kind = notice.model, let pictures = DeviceModels.pictures(of: kind) { return show(notice, kind, pictures, tint, anchor: anchor) }
        let titleWidth = Self.width(of: notice.title, Self.font), detail = notice.detail ?? "", detailWidth = detail.isEmpty ? 0 : Self.width(of: detail, Self.digits)
        let middle = measure(left: 16 + titleWidth + 12, right: 12 + (detailWidth > 0 ? detailWidth + 6 : 0) + 28 + 14, anchor: anchor), edge = width / 2
        Springs.set {
            track.isHidden = true
            fill.isHidden = true
            label.isHidden = false
            place(label, notice.title, Self.font, x: -edge + 16, middle: middle)
            place(icon, Symbols.image(notice.symbol, size: 17, color: tint, variable: nil, scale: scale), center: CGPoint(x: edge - 14 - 14, y: middle))
            value.isHidden = detail.isEmpty
            value.foregroundColor = tint.cgColor
            place(value, detail, Self.digits, x: edge - 14 - 28 - 6 - detailWidth, middle: middle)
        }
    }

    /// Headphones turning on the left, their battery as a ring on the right.
    private func show(_ notice: IslandNotice, _ kind: IslandNotice.Model, _ pictures: [CGImage], _ tint: NSColor, anchor: IslandAnchor) {
        let height = (anchor.hasNotch ? anchor.size.height : 36) - 6, size = CGSize(width: height * DeviceModels.aspect(of: kind), height: height)
        let detail = notice.detail ?? "", detailWidth = detail.isEmpty ? 0 : Self.width(of: detail, Self.digits), side: CGFloat = 20
        let middle = measure(left: 8 + size.width + 8, right: 10 + (detail.isEmpty ? 0 : detailWidth + 7 + side) + 11, anchor: anchor), edge = width / 2
        let isFirst = model.superlayer == nil
        Springs.set {
            for part in [track, fill, label, icon] { part.isHidden = true }
            if isFirst {
                layer.addSublayer(model)
                layer.addSublayer(ring.layer)
            }
            model.bounds = CGRect(origin: .zero, size: size)
            model.contentsGravity = .resizeAspect
            model.position = CGPoint(x: -edge + 8 + size.width / 2, y: middle)
            value.isHidden = detail.isEmpty
            value.foregroundColor = CGColor(gray: 1, alpha: 0.95)
            ring.layer.isHidden = detail.isEmpty
            ring.resize(to: CGSize(width: side, height: side))
            ring.layer.position = CGPoint(x: edge - 11 - side / 2, y: middle)
            place(value, detail, Self.digits, x: edge - 11 - side - 7 - detailWidth, middle: middle)
        }
        ring.show(fraction: Double(detail.filter(\.isNumber)).map { $0 / 100 } ?? 0, color: tint.cgColor)
        guard isFirst, let last = pictures.first else { return }
        Springs.set { model.contents = last }
        guard !Springs.reduceMotion else { return }
        // Fast at first, then slower and slower, until it faces you after three turns.
        let spin = CAKeyframeAnimation(keyPath: "contents"), count = 150, turns = 3.0
        spin.values = (0...count).map { i -> CGImage in
            let t = Double(i) / Double(count), eased = 1 - pow(1 - t, 2.6)
            return pictures[Int((eased * turns * Double(pictures.count)).rounded()) % pictures.count]
        }
        spin.calculationMode = .discrete
        spin.duration = 2.9
        spin.preferredFrameRateRange = Springs.frameRate
        model.add(spin, forKey: "spin")
        Springs.set { model.setValue(0.3, forKeyPath: "transform.scale") }
        Springs.move(model, "transform.scale", to: 1, .init(duration: 0.55, bounce: 0.35))
    }

    // MARK: Media

    /// The cover or the timer's ring on the left, with a red microphone while it is muted; the
    /// waveform or the time left on the right.
    func show(_ glance: MediaGlance?, extras: IslandExtras, cover picture: MediaCover?, peeks: Bool, white: Bool, anchor: IslandAnchor, isFirst: Bool) {
        kind = "media"
        if isFirst {
            Springs.set {
                for part in [icon, label, value, track, fill] { part.isHidden = true }
                for part in [cover, ring.layer, microphone, wave.layer, count, name.layer] { layer.addSublayer(part) }
            }
        }
        let timer = extras.timer, isAlone = glance == nil && timer == nil
        let metrics = WingMetrics(anchor: anchor), left = timer.map { CountdownTimer.text($0.left(at: Date())) }
        // Wide enough for the longest time it will show, so it doesn't change every second.
        let room = left.map { Self.width(of: String($0.map { $0 == ":" ? ":" : "0" }), Self.digits) } ?? 0
        let wing = max(metrics.wing + (extras.isMuted && !isAlone ? Self.microphoneSpace : 0), metrics.gap + room + metrics.gap + 3), resting = anchor.hasNotch ? anchor.size.width + 2 * wing : 2 * wing + 48
        let textWidth = min(glance.map { name.width(of: $0.line) } ?? 0, 340)
        width = peeks ? max(resting, (textWidth + 48).rounded()) : resting
        let middle = metrics.height / 2, center = width / 2 - metrics.gap - metrics.side / 2, end = width / 2 - metrics.gap - 1
        Springs.set {
            cover.bounds = CGRect(x: 0, y: 0, width: metrics.side, height: metrics.side)
            cover.cornerRadius = metrics.radius
            shade.frame = cover.bounds
            ring.resize(to: CGSize(width: metrics.side - 3, height: metrics.side - 3))
            let picture = Symbols.image("mic.slash.fill", size: isAlone ? 14 : 12, color: .systemRed, variable: nil, scale: scale)
            microphone.contents = picture?.picture
            microphone.contentsScale = scale
            microphone.bounds = CGRect(origin: .zero, size: picture?.size ?? .zero)
        }
        let places: [(CALayer, CGPoint)] = [
            (cover, CGPoint(x: -center, y: middle)), (ring.layer, CGPoint(x: -center, y: middle)), (wave.layer, CGPoint(x: center, y: middle)),
            (count, CGPoint(x: end - room / 2, y: middle)), (microphone, CGPoint(x: isAlone ? -center : -center + metrics.side / 2 + Self.microphoneSpace / 2 + 1, y: middle)),
        ]
        for (part, place) in places {
            if isFirst { Springs.set { part.position = place } } else { Springs.move(part, positionTo: place, peeks ? .open : .close) }
        }
        if peeks, let glance {
            name.show(glance.line, width: width - 40, centered: true, scale: scale)
            Springs.set { name.layer.position = CGPoint(x: 0, y: (anchor.hasNotch ? anchor.size.height : 32) + IslandLayout.peekHeight / 2 - 4) }
        }
        Springs.move(name.layer, "opacity", to: peeks ? 1 : 0, .content)
        wave.setColor(white ? .white : picture?.color ?? .white)
        wave.setPlaying(glance?.isPlaying ?? false)
        let isCounting = timer != nil
        for (part, opacity) in [(cover, glance == nil ? 0 : 1), (ring.layer, glance == nil && isCounting ? 1 : 0), (wave.layer, isCounting || glance == nil ? 0 : 1), (count, isCounting ? 1 : 0), (microphone, extras.isMuted ? 1 : 0)] as [(CALayer, CGFloat)] {
            if isFirst { Springs.set { part.opacity = Float(opacity) } } else { Springs.move(part, "opacity", to: opacity, .content) }
        }
        let rests = glance?.isPlaying == false
        for (part, path, value) in [(cover, "transform.scale", rests ? Resting.scale : 1), (shade, "opacity", rests ? Resting.shade : 0)] as [(CALayer, String, CGFloat)] {
            if isFirst { Springs.set { part.setValue(value, forKeyPath: path) } } else { Springs.move(part, path, to: value, .pop) }
        }
        if glance != nil { setCover(picture, flips: !isFirst) }
        if let timer { ring.show(timer) }
        follow(timer)
    }

    /// Changes the text when a second is over. Nothing runs without a running timer.
    private func follow(_ timer: CountdownTimer?) {
        guard timer != counting || (timer?.end != nil && ticker == nil) else { return }
        counting = timer
        ticker?.invalidate()
        ticker = nil
        guard let timer else { return }
        write(timer)
        guard let end = timer.end else { return }
        let next = end.timeIntervalSinceNow.truncatingRemainder(dividingBy: 1) + 0.01
        let new = Timer(fire: Date().addingTimeInterval(max(next, 0.01)), interval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let timer = self.counting { self.write(timer) } }
        }
        new.tolerance = 0.03
        RunLoop.main.add(new, forMode: .common)
        ticker = new
    }

    private func write(_ timer: CountdownTimer) {
        let text = CountdownTimer.text(timer.left(at: Date()))
        Springs.set {
            count.string = text
            count.foregroundColor = (timer.isBreak ? NSColor.systemGreen : .systemOrange).withAlphaComponent(timer.end == nil ? 0.55 : 1).cgColor
            count.bounds = CGRect(x: 0, y: 0, width: Self.width(of: text, Self.digits) + 2, height: ceil(Self.digits.ascender - Self.digits.descender))
        }
    }

    /// It is on its way out.
    func stop() {
        ticker?.invalidate()
        ticker = nil
    }

    /// The player opens: the small cover grows into the big one's place while that fades in.
    func growCover(to center: CGPoint, side: CGFloat) {
        guard kind == "media", !Springs.reduceMotion else { return }
        Springs.move(cover, positionTo: center, .open)
        Springs.move(cover, "transform.scale", to: side / max(cover.bounds.width, 1), .open)
        for part in [wave.layer, name.layer] { Springs.move(part, "opacity", to: 0, .init(duration: 0.12, bounce: 0)) }
    }

    /// Something else sideways: the closed island answers a swipe before the new song is there.
    func nudge(_ step: Int) { Springs.kick(cover, "position.x", by: CGFloat(-step) * 5) }

    /// A new song turns the cover over.
    private func setCover(_ picture: MediaCover?, flips: Bool) {
        guard picture?.name != coverName || cover.contents == nil else { return }
        coverName = picture?.name
        let image: CGImage? = picture?.small
        let placeholder = Symbols.image("music.note", size: 12, color: .white, variable: nil, scale: scale)
        Springs.set {
            cover.contents = image ?? placeholder?.picture
            cover.contentsGravity = image == nil ? .center : .resizeAspectFill
            cover.contentsScale = scale
        }
        guard flips, !Springs.reduceMotion else { return }
        let flip = CASpringAnimation(perceptualDuration: 0.5, bounce: 0.15)
        flip.keyPath = "transform.rotation.y"
        flip.fromValue = -CGFloat.pi * 0.9
        flip.toValue = 0
        flip.duration = flip.settlingDuration
        flip.fillMode = .backwards
        flip.preferredFrameRateRange = Springs.frameRate
        cover.add(flip, forKey: "flip")
    }

    // MARK: Parts

    /// Sets the island's width and returns the content's vertical middle. Beside a notch both
    /// sides are as wide as the wider one, because the notch doesn't move.
    private func measure(left: CGFloat, right: CGFloat, anchor: IslandAnchor) -> CGFloat {
        width = anchor.hasNotch ? anchor.size.width + 2 * max(left, right).rounded(.up) : (left + right + 12).rounded(.up)
        return anchor.hasNotch ? anchor.size.height / 2 : 18
    }

    private static func width(of text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

    private func place(_ layer: CATextLayer, _ text: String, _ font: NSFont, x: CGFloat, middle: CGFloat) {
        layer.string = text
        let size = CGSize(width: Self.width(of: text, font) + 2, height: ceil(font.ascender - font.descender))
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.position = CGPoint(x: x + size.width / 2, y: middle)
    }

    private func place(_ layer: CALayer, _ image: Symbols.Image?, center: CGPoint) {
        layer.contents = image?.picture
        layer.contentsScale = scale
        layer.bounds = CGRect(origin: .zero, size: image?.size ?? .zero)
        layer.position = center
    }
}

/// SF Symbols as pictures for layers. Kept, because a held key asks for the same few over and over.
enum Symbols {
    struct Image {
        var picture: CGImage
        var size: CGSize
    }

    private static var cache: [String: Image] = [:]

    static func image(_ name: String, size: CGFloat, color: NSColor, variable: Double?, scale: CGFloat) -> Image? {
        // A symbol has only a few steps, so there is no point in keeping one per level.
        let step = variable.map { ($0 * 4).rounded(.up) / 4 }
        let key = "\(name) \(size) \(color) \(step ?? -1) \(scale)"
        if let known = cache[key] { return known }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color]))
        let base = step.flatMap { NSImage(systemSymbolName: name, variableValue: $0, accessibilityDescription: nil) } ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
        guard let symbol = base?.withSymbolConfiguration(configuration) else { return nil }
        let box = symbol.size
        guard let context = CGContext(
            data: nil, width: Int(ceil(box.width * scale)), height: Int(ceil(box.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        symbol.draw(in: CGRect(origin: .zero, size: box))
        NSGraphicsContext.restoreGraphicsState()
        guard let picture = context.makeImage() else { return nil }
        let image = Image(picture: picture, size: box)
        if cache.count > 60 { cache.removeAll() }
        cache[key] = image
        return image
    }
}
