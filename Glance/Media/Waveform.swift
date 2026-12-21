import AppKit
import QuartzCore
import SwiftUI

/// Bars that dance while something plays. They don't listen to the music.
///
/// Each bar has a long, irregular loop of its own that the window server plays, at a
/// modest frame rate, so the app does nothing while it runs.
final class Waveform {
    let layer = CALayer()
    let size: CGSize
    private var bars: [CALayer] = []
    private(set) var isPlaying = false
    private static let rest: CGFloat = 0.18
    private static let frameRate = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)

    init(count: Int = 5, width: CGFloat = 2.5, gap: CGFloat = 2, height: CGFloat = 14) {
        size = CGSize(width: CGFloat(count) * (width + gap) - gap, height: height)
        layer.bounds = CGRect(origin: .zero, size: size)
        for i in 0..<count {
            let bar = CALayer()
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            bar.position = CGPoint(x: width / 2 + CGFloat(i) * (width + gap), y: height / 2)
            bar.cornerRadius = width / 2
            bar.backgroundColor = .white
            bar.setValue(Self.rest, forKeyPath: "transform.scale.y")
            layer.addSublayer(bar)
            bars.append(bar)
        }
    }

    func setColor(_ color: CGColor) {
        for bar in bars where bar.backgroundColor != color { Springs.fade(bar, "backgroundColor", to: color, duration: 0.4) }
    }

    func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        for (i, bar) in bars.enumerated() {
            guard playing, !Springs.reduceMotion else {
                let shown = bar.presentation()?.value(forKeyPath: "transform.scale.y") ?? Self.rest
                bar.removeAnimation(forKey: "dance")
                let settle = CABasicAnimation(keyPath: "transform.scale.y")
                settle.fromValue = shown
                // Standing still, but clearly on.
                let end = playing ? [0.5, 0.85, 0.6, 1, 0.45, 0.7][i % 6] : Self.rest
                settle.toValue = end
                settle.duration = 0.25
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                Springs.set { bar.setValue(end, forKeyPath: "transform.scale.y") }
                bar.add(settle, forKey: "settle")
                continue
            }
            bar.add(Self.dance(isOuter: i == 0 || i == bars.count - 1), forKey: "dance")
        }
    }

    private static func dance(isOuter: Bool) -> CAAnimation {
        let steps = 22, animation = CAKeyframeAnimation(keyPath: "transform.scale.y"), top: CGFloat = isOuter ? 0.72 : 1
        var values = (0..<steps).map { i -> CGFloat in
            // Up and down in turn, by a different amount each time. All random would look like noise.
            i.isMultiple(of: 2) ? .random(in: 0.22...0.5) * top : .random(in: 0.6...1) * top
        }
        values.append(values[0])
        animation.values = values
        animation.calculationMode = .cubic
        animation.duration = Double.random(in: 4.2...5.4)
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = frameRate
        // Not all from the same beat.
        animation.timeOffset = .random(in: 0...4)
        return animation
    }
}

/// The waveform in SwiftUI.
struct WaveformView: NSViewRepresentable {
    let isPlaying: Bool
    let color: CGColor

    final class Host: NSView {
        let wave = Waveform(count: 6, width: 2.5, gap: 2, height: 16)
        override init(frame: NSRect) {
            super.init(frame: frame)
            layer = CALayer()
            wantsLayer = true
            layer?.addSublayer(wave.layer)
        }
        required init?(coder: NSCoder) { nil }
        override var intrinsicContentSize: NSSize { wave.size }
        override func layout() {
            super.layout()
            Springs.set { wave.layer.position = CGPoint(x: bounds.midX, y: bounds.midY) }
        }
    }

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.wave.setColor(color)
        view.wave.setPlaying(isPlaying)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? { nsView.wave.size }
}

/// One line of text that slides when it is too long for its space.
final class MarqueeLayer {
    let layer = CALayer()
    private let first = CATextLayer(), second = CATextLayer(), fadeOut = CAGradientLayer()
    private var shown: (text: String, width: CGFloat)?
    private static let gap: CGFloat = 36, speed: CGFloat = 32, pause: TimeInterval = 1.6

    init(font: NSFont, color: CGColor) {
        for part in [first, second] {
            part.font = font
            part.fontSize = font.pointSize
            part.foregroundColor = color
            part.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer.addSublayer(part)
        }
        self.font = font
        fadeOut.startPoint = CGPoint(x: 0, y: 0.5)
        fadeOut.endPoint = CGPoint(x: 1, y: 0.5)
    }

    private let font: NSFont
    var height: CGFloat { ceil(font.ascender - font.descender) }
    func width(of text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1 }

    /// Centered or leading when it fits, sliding when it doesn't.
    func show(_ text: String, width: CGFloat, centered: Bool, scale: CGFloat) {
        guard shown?.text != text || shown?.width != width else { return }
        shown = (text, width)
        let length = self.width(of: text), slides = length > width && !Springs.reduceMotion, edge = NSNumber(value: Double(1 - 14 / max(width, 28)))
        Springs.set {
            layer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            layer.masksToBounds = true
            for (part, x) in [(first, slides || !centered ? 0 : max(0, (width - length) / 2)), (second, length + Self.gap)] {
                part.removeAllAnimations()
                part.string = text
                part.contentsScale = scale
                part.truncationMode = slides ? .none : .end
                part.bounds = CGRect(x: 0, y: 0, width: slides ? length : min(length, width), height: height)
                part.position = CGPoint(x: x, y: height / 2)
            }
            second.isHidden = !slides
            fadeOut.frame = layer.bounds
            fadeOut.removeAllAnimations()
            fadeOut.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
            fadeOut.locations = [-0.2, 0, edge, 1]
            layer.mask = length > width ? fadeOut : nil
        }
        guard slides else { return }
        let way = length + Self.gap, duration = Self.pause + Double(way / Self.speed)
        for part in [first, second] {
            let slide = CAKeyframeAnimation(keyPath: "position.x")
            slide.values = [0, 0, -way]
            slide.keyTimes = [0, NSNumber(value: Self.pause / duration), 1]
            slide.isAdditive = true
            slide.duration = duration
            slide.repeatCount = .infinity
            slide.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            part.add(slide, forKey: "slide")
        }
        // On the left it fades only while it moves; at rest the first letter is whole.
        let left = CAKeyframeAnimation(keyPath: "locations"), start = Self.pause / duration, soft = [0, NSNumber(value: Double(14 / max(width, 28))), edge, 1], whole = [-0.2, 0, edge, 1]
        left.values = [whole, whole, soft, soft, whole]
        left.keyTimes = [0, NSNumber(value: start), NSNumber(value: min(start + 0.05, 0.9)), 0.96, 1]
        left.duration = duration
        left.repeatCount = .infinity
        left.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        fadeOut.add(left, forKey: "left")
    }
}

struct MarqueeText: NSViewRepresentable {
    let text: String
    let font: NSFont
    var color = CGColor(gray: 1, alpha: 1)
    var isCentered = false

    final class Host: NSView {
        let line: MarqueeLayer
        var text = "", isCentered = false
        init(font: NSFont, color: CGColor) {
            line = MarqueeLayer(font: font, color: color)
            super.init(frame: .zero)
            layer = CALayer()
            wantsLayer = true
            layer?.addSublayer(line.layer)
            line.layer.anchorPoint = .zero
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            line.show(text, width: bounds.width, centered: isCentered, scale: window?.backingScaleFactor ?? 2)
        }
    }

    func makeNSView(context: Context) -> Host { Host(font: font, color: color) }
    func updateNSView(_ view: Host, context: Context) {
        view.text = text
        view.isCentered = isCentered
        view.needsLayout = true
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        view.setAccessibilityValue(text)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.line.width(of: text), height: nsView.line.height)
    }
}
