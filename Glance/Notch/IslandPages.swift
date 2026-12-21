import GlanceCore
import SwiftUI

/// What the opened pages show. Read when a page opens and updated by events after that.
@Observable
final class IslandPagesModel {
    var battery: BatteryWatch.State?
    var devices: [DeviceBattery] = []
    var levels: [LevelKind: LevelReading] = [:]
    /// The pages there are now, for the dots.
    var pages = IslandPage.allCases.filter { $0 != .nowPlaying }
    var media: MediaService?
    @ObservationIgnored var showOutputs: (() -> Void)?
    @ObservationIgnored var onSet: ((LevelKind, Double) -> Void)?
    @ObservationIgnored var onTurn: ((IslandPage) -> Void)?
    /// Called when a page is about to show, and when the island has closed.
    @ObservationIgnored var onOpen: (() -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?
}

/// One page of the opened island.
struct IslandPageView: View {
    let page: IslandPage
    let model: IslandPagesModel
    let metrics: PageMetrics

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case .overview: OverviewPage(model: model, metrics: metrics)
                case .nowPlaying: if let media = model.media { NowPlayingPage(media: media, model: model, metrics: metrics) }
                case .controls: ControlsPage(model: model, metrics: metrics)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            dots
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(model.pages, id: \.self) { dot in
                Button { model.onTurn?(dot) } label: {
                    Circle().fill(.white.opacity(dot == page ? 0.9 : 0.28)).frame(width: 5, height: 5).frame(width: 13, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dot.title)
                .accessibilityAddTraits(dot == page ? .isSelected : [])
            }
        }
        .padding(.bottom, 2)
    }
}

extension IslandPage {
    var title: String {
        switch self {
        case .overview: "Date and batteries"
        case .nowPlaying: "Now playing"
        case .controls: "Sound and brightness"
        }
    }
}

// MARK: Date, time and batteries

private struct OverviewPage: View {
    let model: IslandPagesModel
    let metrics: PageMetrics

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    HStack(alignment: .top) {
                        CalendarLeaf(date: timeline.date).frame(width: metrics.corner - 20, alignment: .leading).padding(.leading, 20)
                        Spacer()
                        if let battery = model.battery {
                            BatteryRing(battery: battery).frame(width: metrics.square, height: metrics.square).padding([.top, .trailing], PageMetrics.edge)
                        }
                    }
                    VStack(spacing: 1) {
                        Text(timeline.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                            .font(.system(size: 42, weight: .medium, design: .rounded)).monospacedDigit()
                        if let left = model.battery?.timeLeft {
                            Text(left).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .lineLimit(1).fixedSize()
                    .frame(maxHeight: .infinity)
                    .padding(.top, max(metrics.inset - 4, 8))
                }
                .frame(height: metrics.top + 18)
                if !model.devices.isEmpty { DeviceTile(devices: model.devices).padding(.horizontal, 16).padding(.top, 8) }
            }
        }
    }
}

/// Like a page of a wall calendar, with its top line up in the corner.
private struct CalendarLeaf: View {
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: -3) {
            // The whole name if the corner is wide enough for it.
            ViewThatFits(in: .horizontal) {
                Text(date, format: .dateTime.weekday(.wide))
                Text(date, format: .dateTime.weekday(.abbreviated))
            }
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.red).lineLimit(1).padding(.trailing, 5)
            Text(date, format: .dateTime.day()).font(.system(size: 46, weight: .light)).monospacedDigit()
            Text(date, format: .dateTime.month(.wide)).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.55)).fixedSize()
        }
        .padding(.top, 13)
        .accessibilityElement(children: .combine)
    }
}

private struct BatteryRing: View {
    let battery: BatteryWatch.State

    var body: some View {
        let color: Color = battery.isPluggedIn ? .green : battery.percentage <= 20 ? .red : .white
        ZStack {
            Ring(value: battery.percentage, color: color, width: 5)
            VStack(spacing: -1) {
                if battery.isPluggedIn { Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(color) }
                Text("\(battery.percentage)").font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(battery.percentage) percent\(battery.isPluggedIn ? ", plugged in" : "")")
    }
}

private struct Ring: View {
    let value: Int
    let color: Color
    let width: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: width)
            Circle().trim(from: 0, to: Double(value) / 100).stroke(color, style: .init(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .padding(width / 2)
    }
}

/// Batteries of up to four other devices.
private struct DeviceTile: View {
    let devices: [DeviceBattery]

    var body: some View {
        let shown = devices.prefix(4), isFull = shown.count == 4
        HStack(spacing: 0) {
            ForEach(shown) { device in
                // Four fit exactly, so they share the gaps. Fewer get a column each.
                if isFull, device.id != shown.first?.id { Spacer(minLength: 2) }
                HStack(spacing: 6) {
                    ZStack {
                        Ring(value: device.percentage, color: device.isLow ? .red : device.isCharging ? .green : .white, width: 3)
                        Image(systemName: device.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                    }
                    .frame(width: 31, height: 31)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(device.name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.55)).minimumScaleFactor(0.8)
                        Text(device.level).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(device.isLow ? .red : .white)
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: isFull ? nil : .infinity)
                .help("\(device.name): \(device.isRough ? "about " : "")\(device.percentage)%")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(device.name), \(device.isRough ? "about " : "")\(device.percentage) percent\(device.isCharging ? ", charging" : "")")
            }
        }
        .padding(.horizontal, isFull ? 11 : 5)
        .frame(height: 48)
        .background(.white.opacity(0.09), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

// MARK: Sliders

private struct ControlsPage: View {
    let model: IslandPagesModel
    let metrics: PageMetrics

    var body: some View {
        VStack(spacing: 0) {
            // The corners say what the sliders' page would otherwise hide.
            HStack {
                TimelineView(.everyMinute) { Text($0.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute()) }
                Spacer()
                if let battery = model.battery {
                    HStack(spacing: 3) {
                        if battery.isPluggedIn { Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.green) }
                        Text("\(battery.percentage)%")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Battery \(battery.percentage) percent")
                }
            }
            .font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
            .padding(.horizontal, 24)
            .frame(height: max(metrics.inset, 38) + 4)
            VStack(spacing: 6) {
                ForEach(LevelKind.allCases, id: \.self) { kind in
                    if let reading = model.levels[kind] { LevelSlider(reading: reading) { model.onSet?(kind, $0) } }
                }
            }
            .padding(.horizontal, 24)
            .frame(maxHeight: .infinity)
        }
    }
}

private struct LevelSlider: View {
    let reading: LevelReading
    let change: (Double) -> Void
    @State private var isHovered = false
    @State private var isDragging = false

    private var symbol: String {
        switch reading.kind {
        case .sound: reading.shown == 0 ? "speaker.slash.fill" : reading.symbol ?? "speaker.wave.2.fill"
        case .display: "sun.max.fill"
        case .keyboard: "light.max"
        }
    }

    private var title: String {
        switch reading.kind {
        case .sound: "Volume"
        case .display: "Brightness"
        case .keyboard: "Keyboard light"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(width: 24).foregroundStyle(.white.opacity(0.9))
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(.white).frame(width: max(reading.shown == 0 ? 0 : 11, box.size.width * reading.shown))
                }
                .frame(height: isHovered || isDragging ? 14 : 11)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        change(min(max(drag.location.x / box.size.width, 0), 1))
                    }
                    .onEnded { _ in isDragging = false })
                .animation(.spring(duration: 0.22), value: isHovered || isDragging)
            }
            .onHover { isHovered = $0 }
            Text("\(reading.percentage)%").font(.system(size: 13, weight: .medium)).monospacedDigit().frame(width: 40, alignment: .trailing).foregroundStyle(.white.opacity(0.6))
        }
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(reading.percentage) percent")
        .accessibilityAdjustableAction { change(min(max(reading.value + ($0 == .increment ? 0.0625 : -0.0625), 0), 1)) }
    }
}
