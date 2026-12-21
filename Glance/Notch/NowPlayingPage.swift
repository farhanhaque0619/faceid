import GlanceCore
import SwiftUI

/// The player: cover, names, position and controls. The cover sits in the corner beside
/// the camera and the names start right below it.
struct NowPlayingPage: View {
    let media: MediaService
    let model: IslandPagesModel
    let metrics: PageMetrics

    var body: some View {
        if let source = media.current {
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: 16) {
                    CoverButton(media: media, source: source, side: metrics.square)
                    names(source).frame(maxWidth: .infinity, alignment: .leading)
                    WaveformView(isPlaying: source.isPlaying, color: waveColor).fixedSize().frame(height: metrics.square).padding(.trailing, 7).accessibilityHidden(true)
                }
                .padding(.horizontal, PageMetrics.edge)
                .frame(height: metrics.top, alignment: .bottom)
                Scrubber(source: source) { media.seek(to: $0) }.padding(.horizontal, 22).padding(.top, 13)
                HStack {
                    ControlButton(symbol: "shuffle", size: 15, title: "Shuffle", isDim: !media.shuffles, isOn: media.canShuffle) { media.toggleShuffle() }
                    Spacer()
                    ControlButton(symbol: "backward.fill", size: 19, title: "Previous", isOn: source.accepts(.previous)) { media.send(.previous) }
                    Spacer()
                    ControlButton(symbol: source.isPlaying ? "pause.fill" : "play.fill", size: 28, title: source.isPlaying ? "Pause" : "Play") { media.send(.toggle) }
                    Spacer()
                    ControlButton(symbol: "forward.fill", size: 19, title: "Next", isOn: source.accepts(.next)) { media.send(.next) }
                    Spacer()
                    ControlButton(symbol: model.levels[.sound]?.symbol ?? "hifispeaker.fill", size: 15, title: "Output: \(model.levels[.sound]?.name ?? "")", isDim: true) { model.showOutputs?() }
                }
                .frame(height: 30)
                .padding(.horizontal, 24)
                .padding(.top, 18)
            }
        }
    }

    private var waveColor: CGColor { media.wave == .white ? .white : media.cover?.color ?? .white }

    private func names(_ source: MediaSource) -> some View {
        ZStack(alignment: .leading) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    MarqueeText(text: source.title.isEmpty ? source.name : source.title, font: .systemFont(ofSize: 14, weight: .semibold))
                    if source.isExplicit {
                        Image(systemName: "e.square.fill").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).accessibilityLabel("Explicit")
                    }
                }
                MarqueeText(text: source.artist.isEmpty ? source.name : source.artist, font: .systemFont(ofSize: 13), color: CGColor(gray: 1, alpha: 0.55))
            }
            .id(source.title + source.artist)
            .transition(.asymmetric(insertion: .offset(x: 26 * media.direction).combined(with: .opacity), removal: .offset(x: -26 * media.direction).combined(with: .opacity)))
        }
        .animation(.spring(duration: 0.38, bounce: 0.12), value: source.title + source.artist)
    }
}

/// Opens the app the song comes from.
private struct CoverButton: View {
    let media: MediaService
    let source: MediaSource
    let side: CGFloat

    var body: some View {
        Button { media.openApp() } label: {
            ZStack {
                if let cover = media.cover {
                    Image(decorative: cover.image, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: side, height: side).id(cover.name)
                        .transition(.asymmetric(insertion: .offset(x: side * media.direction), removal: .offset(x: -side * media.direction)))
                } else {
                    ZStack {
                        Color.white.opacity(0.12)
                        Image(systemName: "music.note").font(.system(size: 22)).foregroundStyle(.white.opacity(0.6))
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: side * 0.24, style: .continuous))
            .scaleEffect(source.isPlaying ? 1 : 0.92)
            .animation(.spring(duration: 0.35, bounce: 0.25), value: source.isPlaying)
            .animation(.spring(duration: 0.42, bounce: 0), value: media.cover?.name)
        }
        .buttonStyle(.plain)
        .help("Open \(source.name)")
        .accessibilityLabel("Open \(source.name)")
    }
}

private struct Scrubber: View {
    let source: MediaSource
    let seek: (TimeInterval) -> Void
    /// Where the finger is, from 0 to 1.
    @State private var drag: Double?
    @State private var isHovered = false

    var body: some View {
        // Only runs while the page is open.
        TimelineView(.periodic(from: .now, by: source.isPlaying && drag == nil ? 0.5 : 3600)) { timeline in
            let time = drag.map { $0 * source.duration } ?? source.position(at: timeline.date.timeIntervalSince1970)
            HStack(spacing: 9) {
                Text(MediaSource.clock(time)).fixedSize().frame(minWidth: 24, alignment: .leading)
                if source.isEndless {
                    Capsule().fill(.white.opacity(0.2)).frame(height: 6)
                    Text("LIVE")
                } else {
                    bar(time / source.duration)
                    Text("-" + MediaSource.clock(source.duration - time)).fixedSize().frame(minWidth: 28, alignment: .trailing)
                }
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.5)).lineLimit(1)
        }
        .frame(height: 14)
    }

    private func bar(_ progress: Double) -> some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(.white.opacity(isHovered || drag != nil ? 1 : 0.62)).frame(width: max(6, box.size.width * min(max(progress, 0), 1)))
            }
            .frame(height: isHovered || drag != nil ? 9 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .allowsHitTesting(source.accepts(.seek))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag = min(max($0.location.x / box.size.width, 0), 1) }
                .onEnded { _ in
                    if let drag { seek(drag * source.duration) }
                    drag = nil
                })
            .animation(.spring(duration: 0.22), value: isHovered || drag != nil)
            .animation(.linear(duration: drag == nil && source.isPlaying ? 0.5 : 0), value: progress)
        }
        .onHover { isHovered = $0 }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(MediaSource.clock(progress * source.duration))
        .accessibilityAdjustableAction { seek(min(max(progress * source.duration + ($0 == .increment ? 10 : -10), 0), source.duration)) }
    }
}

private struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    let title: String
    var isDim = false
    /// Off for what the app doesn't offer.
    var isOn = true
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).contentTransition(.symbolEffect(.replace.downUp))
                .foregroundStyle(.white.opacity(!isOn ? 0.2 : isDim && !isHovered ? 0.5 : 1))
                .frame(width: 36, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .disabled(!isOn)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }

    private struct Pressed: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.scaleEffect(configuration.isPressed ? 0.82 : 1).animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
        }
    }
}
