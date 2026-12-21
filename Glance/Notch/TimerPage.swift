import GlanceCore
import SwiftUI

/// Sets a countdown, and shows it while it runs.
struct TimerPage: View {
    let service: TimerService
    let metrics: PageMetrics
    @State private var minutes = 10

    var body: some View {
        Group {
            if let timer = service.current { running(timer) } else { setting }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, max(metrics.inset, 34) + 6)
        .overlay(alignment: .topLeading) {
            if let timer = service.current, !timer.isFinished {
                TimerRing(timer: timer, width: 5).frame(width: metrics.square, height: metrics.square).padding([.top, .leading], PageMetrics.edge)
            } else {
                Label("Timer", systemImage: "timer").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
                    .fixedSize().frame(height: 38).padding(.leading, 20)
            }
        }
    }

    // MARK: Setting

    private var setting: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                RoundButton(symbol: "minus", title: "Less") { minutes = Self.step(minutes, by: -1) }
                Text("\(minutes):00").font(.system(size: 40, weight: .medium, design: .rounded)).monospacedDigit().contentTransition(.numericText(value: Double(minutes)))
                    .frame(width: 132).lineLimit(1).minimumScaleFactor(0.7)
                    .animation(.snappy(duration: 0.2), value: minutes)
                    .accessibilityLabel("\(minutes) minutes")
                RoundButton(symbol: "plus", title: "More") { minutes = Self.step(minutes, by: 1) }
                Pill(title: "Start", tint: .orange) { service.start(minutes: minutes) }
            }
            .frame(height: 44)
            HStack(spacing: 6) {
                ForEach(CountdownTimer.presets, id: \.self) { preset in
                    Pill(title: "\(preset)", isWide: false) { service.start(minutes: preset) }.accessibilityLabel("Start \(preset) minutes")
                }
            }
            .padding(.horizontal, 20)
        }
    }

    /// One minute at a time below ten, then five.
    static func step(_ minutes: Int, by direction: Int) -> Int {
        let size = minutes < 10 || (minutes == 10 && direction < 0) ? 1 : 5
        return min(max(direction > 0 ? minutes + size : minutes - size, CountdownTimer.minutesRange.lowerBound), 180)
    }

    // MARK: Running

    private func running(_ timer: CountdownTimer) -> some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                // In step with the end, so that it changes exactly when a second is over.
                TimelineView(.periodic(from: (timer.end ?? .now).addingTimeInterval(-86_400), by: 1)) { timeline in
                    Text(timer.isFinished ? "Time\u{2019}s Up" : CountdownTimer.text(timer.left(at: timeline.date)))
                        .font(.system(size: timer.isFinished ? 32 : 40, weight: .medium, design: .rounded)).monospacedDigit()
                        .foregroundStyle(timer.isFinished ? .orange : .white.opacity(timer.end == nil ? 0.5 : 1))
                }
                Group {
                    if let end = timer.end { Text("until \(end, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())") } else { Text(timer.isFinished ? CountdownTimer.name(timer.length) : "Paused") }
                }
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            }
            .frame(height: 62)
            HStack(spacing: 8) {
                if timer.isFinished {
                    Pill(title: "Again") { service.start(minutes: Int((timer.length / 60).rounded())) }
                    Pill(title: "Done", tint: .orange) { service.cancel() }
                } else {
                    Pill(title: "Cancel") { service.cancel() }
                    Pill(title: "+1 min") { service.add(minutes: 1) }
                    Pill(title: "+5 min") { service.add(minutes: 5) }
                    Pill(title: timer.end == nil ? "Resume" : "Pause", tint: .orange) { service.toggle() }
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

/// Runs down by itself: one animation from the window server, nothing to redraw.
struct TimerRing: NSViewRepresentable {
    let timer: CountdownTimer
    let width: CGFloat

    final class Host: NSView {
        let ring: RingLayer
        init(width: CGFloat) {
            ring = RingLayer(width: width)
            super.init(frame: .zero)
            layer = CALayer()
            wantsLayer = true
            layer?.addSublayer(ring.layer)
        }
        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            Springs.set {
                ring.resize(to: bounds.size)
                ring.layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            }
        }
    }

    func makeNSView(context: Context) -> Host { Host(width: width) }
    func updateNSView(_ view: Host, context: Context) { view.ring.show(timer) }
}

/// The ring itself, also used beside the closed notch.
final class RingLayer {
    let layer = CALayer()
    private let track = CAShapeLayer(), fill = CAShapeLayer(), width: CGFloat
    private var shown: CountdownTimer?

    init(width: CGFloat) {
        self.width = width
        for part in [track, fill] {
            part.fillColor = nil
            part.lineWidth = width
            part.lineCap = .round
            layer.addSublayer(part)
        }
        track.strokeColor = CGColor(gray: 1, alpha: 0.18)
        fill.strokeColor = NSColor.systemOrange.cgColor
        fill.strokeEnd = 0
    }

    func resize(to size: CGSize) {
        layer.bounds = CGRect(origin: .zero, size: size)
        let radius = (min(size.width, size.height) - width) / 2, path = CGMutablePath()
        // From the top, clockwise in a flipped layer.
        path.addArc(center: CGPoint(x: size.width / 2, y: size.height / 2), radius: max(radius, 1), startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        for part in [track, fill] {
            part.frame = layer.bounds
            part.path = path
        }
    }

    /// Fills up to a level, for a battery.
    func show(fraction: Double, color: CGColor) {
        shown = nil
        Springs.set { fill.strokeColor = color }
        Springs.move(fill, "strokeEnd", to: fraction, .init(duration: 0.9, bounce: 0))
    }

    func show(_ timer: CountdownTimer) {
        guard timer != shown else { return }
        shown = timer
        let now = Date(), fraction = timer.fraction(at: now)
        fill.removeAnimation(forKey: "count")
        Springs.set { fill.strokeEnd = timer.end == nil ? fraction : 0 }
        guard timer.end != nil, fraction > 0 else { return }
        let count = CABasicAnimation(keyPath: "strokeEnd")
        count.fromValue = fraction
        count.toValue = 0
        count.duration = timer.left(at: now)
        count.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 30, preferred: 10)
        fill.add(count, forKey: "count")
    }
}

struct RoundButton: View {
    let symbol: String, title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .bold)).frame(width: 32, height: 32).background(.white.opacity(0.14), in: .circle).contentShape(.circle)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(title)
    }
}

struct Pill: View {
    let title: String
    var tint: Color?
    var isWide = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).fixedSize()
                .foregroundStyle(tint == nil ? .white : .black)
                .padding(.horizontal, isWide ? 13 : 0).frame(maxWidth: isWide ? nil : .infinity).frame(height: 32)
                .background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.white.opacity(0.14)), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressedStyle())
    }
}

struct PressedStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.9 : 1).animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}
