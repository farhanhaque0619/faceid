import AppKit
import GlanceCore
import SwiftUI

/// The player on the lock screen: a small card of its own, well away from the password
/// field.
///
/// What keeps it out of the way there:
/// - Its window can't take the keyboard, so every key goes to the login window.
/// - It is only as large as the card. Clicks beside it go to whatever is behind.
/// - It offers play, skip and the position. Nothing on it opens an app or shows more
///   than the song.
/// - The watchdog that removes the notch when Glance hangs removes this as well.
/// - Face unlock doesn't know about it and works the same.
final class LockScreenPlayer {
    private let media: MediaService
    private let settings: SettingsStore
    private let notch: NotchController
    private var panel: OverlayPanel?
    private var isLocked = false, isDisplayAwake = true
    private var tokens: [any NSObjectProtocol] = []
    static let card = CGSize(width: 360, height: 156), margin: CGFloat = 26

    init(media: MediaService, settings: SettingsStore, notch: NotchController) {
        self.media = media
        self.settings = settings
        self.notch = notch
        for (name, isAwake) in [(NSWorkspace.screensDidSleepNotification, false), (NSWorkspace.screensDidWakeNotification, true)] {
            tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isDisplayAwake = isAwake
                    self?.update()
                }
            })
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        })
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        update()
    }

    /// Also with every change of the song.
    func update() {
        let options = settings.values.island.media
        let wanted = isLocked && isDisplayAwake && options.isOn && options.showsOnLockScreen && media.current != nil && media.isFresh
        guard wanted != (panel != nil) else { return }
        if wanted { show() } else { hide() }
        notch.hasLockScreenPlayer = panel != nil
    }

    private func show() {
        let size = CGSize(width: Self.card.width + 2 * Self.margin, height: Self.card.height + 2 * Self.margin)
        let host = CardHost(rootView: LockScreenCard(media: media).frame(width: Self.card.width, height: Self.card.height).padding(Self.margin))
        host.sizingOptions = []
        let panel = OverlayPanel(size: size, level: Int(CGShieldingWindowLevel()) + 1, content: host, isInteractive: true)
        self.panel = panel
        place()
        panel.alphaValue = 0
        panel.present(onLockScreen: true)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.35; panel.animator().alphaValue = 1 }
    }

    private func hide() {
        guard let old = panel else { return }
        panel = nil
        // Unlocked or asleep: gone at once, so that nothing is left over the desktop.
        old.dismiss()
        old.contentView = nil
    }

    private func place() {
        guard let panel, let screen = NSScreen.screens.first else { return }
        panel.setFrameOrigin(Self.origin(in: screen.frame, height: settings.values.island.media.lockScreenHeight, size: panel.frame.size))
    }

    /// `height`: where the middle of the card is, from 0 at the top to 1 at the bottom.
    static func origin(in screen: CGRect, height: Double, size: CGSize) -> CGPoint {
        CGPoint(x: (screen.midX - size.width / 2).rounded(), y: (screen.maxY - screen.height * height - size.height / 2).rounded())
    }

    private final class CardHost<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

struct LockScreenCard: View {
    let media: MediaService
    @State private var art: BackdropArt?

    var body: some View {
        if let source = media.current {
            VStack(spacing: 0) {
                HStack(spacing: 13) {
                    picture.modifier(Resting(isPlaying: source.isPlaying))
                    VStack(alignment: .leading, spacing: 1) {
                        MarqueeText(text: source.title.isEmpty ? source.name : source.title, font: .systemFont(ofSize: 15, weight: .semibold))
                        MarqueeText(text: source.artist.isEmpty ? source.name : source.artist, font: .systemFont(ofSize: 13), color: CGColor(gray: 1, alpha: 0.65))
                    }
                    WaveformView(isPlaying: source.isPlaying, color: media.wave == .white ? .white : media.cover?.color ?? .white).fixedSize().accessibilityHidden(true)
                }
                .frame(height: 52)
                Scrubber(source: source, color: media.barColor) { media.seek(to: $0) }.padding(.top, 11)
                HStack(spacing: 40) {
                    ControlButton(symbol: "backward.fill", size: 19, title: "Previous", isOn: source.accepts(.previous)) { media.send(.previous) }
                    ControlButton(symbol: source.isPlaying ? "pause.fill" : "play.fill", size: 27, title: source.isPlaying ? "Pause" : "Play") { media.send(.toggle) }
                    ControlButton(symbol: "forward.fill", size: 19, title: "Next", isOn: source.accepts(.next)) { media.send(.next) }
                }
                .padding(.top, 10)
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.white)
            .background {
                ZStack {
                    Color(white: 0.1)
                    if let art {
                        Image(decorative: art.base, scale: 1).resizable()
                        Color.black.opacity(max(art.dimming, 0.4))
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.14)) }
            .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
            .environment(\.colorScheme, .dark)
            .task(id: media.cover?.name) { if let image = media.cover?.image { art = await BackdropArt.make(from: image) } else { art = nil } }
        }
    }

    private var picture: some View {
        Group {
            if let cover = media.cover { Image(decorative: cover.image, scale: 1).resizable().aspectRatio(contentMode: .fill) } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}
