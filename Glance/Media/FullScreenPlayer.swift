import AppKit
import GlanceCore
import IOKit.pwr_mgt
import SwiftUI

/// The player over the whole display, while the Mac is unlocked. Opened by
/// right-clicking the notch, with a key, or as a screen saver; Escape or a click on the
/// cross closes it, and the screen saver goes with any key or movement.
///
/// It is a panel above the menu bar and not a full-screen space, so it opens and closes
/// at once. It takes the keyboard while the app you were in stays the active one. It
/// closes by itself when the Mac locks, when nothing is playing any more, and, with one
/// display, when you switch to another app.
final class FullScreenPlayer {
    @Observable
    final class State {
        var isShown = false
        /// The pointer has rested for a while: only the cover, the names and the light stay.
        var isIdle = false
        var isKeptAwake = false
        /// Opened by itself, so the first sign of life closes it.
        var isSaver = false
        @ObservationIgnored var onClose: (() -> Void)?
        @ObservationIgnored var onKeepAwake: ((Bool) -> Void)?
        @ObservationIgnored var showOutputs: (() -> Void)?
        @ObservationIgnored var onMove: (() -> Void)?
    }

    /// The display it covers now.
    var onChange: ((CGDirectDisplayID?) -> Void)?
    let state = State()
    private let media: MediaService
    private var window: PlayerWindow?
    private var assertion: IOPMAssertionID?
    private var watching: Timer?
    private var openedAt: TimeInterval = 0
    private var resting: Task<Void, Never>?
    private var tokens: [(NotificationCenter, any NSObjectProtocol)] = []
    private let level: NSWindow.Level, activates: Bool
    private static let restTime: Duration = .seconds(3)
    var isOpen: Bool { window != nil }

    /// `level` and `activates` are for checks that shouldn't cover the screen.
    init(media: MediaService, level: NSWindow.Level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2), activates: Bool = true) {
        self.media = media
        self.level = level
        self.activates = activates
        state.onClose = { [weak self] in self?.close() }
        state.onMove = { [weak self] in self?.moved() }
    }

    func open(on screen: NSScreen? = NSScreen.main, asSaver: Bool = false, keepsDisplayOn: Bool = false) {
        guard window == nil, media.current != nil, let screen else { return }
        let window = PlayerWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.level = level
        // As a screen saver it may have to come over another app's full-screen space.
        window.collectionBehavior = asSaver ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle] : [.fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView: FullScreenPlayerView(media: media, state: state))
        window.setFrame(screen.frame, display: false)
        window.alphaValue = 0
        window.onKey = { [weak self] in self?.pressed($0) ?? false }
        self.window = window
        state.isIdle = asSaver
        state.isSaver = asSaver
        state.isShown = false
        openedAt = MonotonicClock.now()
        observe()
        window.orderFrontRegardless()
        if activates { window.makeKey() }
        if asSaver { watchForLife(keepsDisplayOn: keepsDisplayOn) }
        NSAnimationContext.runAnimationGroup { $0.duration = Springs.reduceMotion ? 0.15 : asSaver ? 1.2 : 0.35; window.animator().alphaValue = 1 }
        DispatchQueue.main.async { self.state.isShown = true }
        moved()
        report()
    }

    func close(animated: Bool = true) {
        guard let window else { return }
        self.window = nil
        resting?.cancel()
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        NSCursor.setHiddenUntilMouseMoves(false)
        state.isShown = false
        state.isSaver = false
        watching?.invalidate()
        watching = nil
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
        let finish: @MainActor @Sendable () -> Void = {
            window.orderOut(nil)
            // Not kept: the closed player costs nothing.
            window.contentView = nil
        }
        report()
        guard animated else { return finish() }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; window.animator().alphaValue = 0 } completionHandler: { MainActor.assumeIsolated { finish() } }
    }

    /// Nobody was there. As soon as someone is, it goes, wherever the pointer or the keyboard is.
    private func watchForLife(keepsDisplayOn: Bool) {
        NSCursor.setHiddenUntilMouseMoves(true)
        watching = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, MonotonicClock.now() - self.openedAt > 0.8, PlayerSaver.idleTime() < 0.6 else { return }
                self.close()
            }
        }
        var id = IOPMAssertionID(0)
        if keepsDisplayOn, IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Glance shows the full-screen player" as CFString, &id) == kIOReturnSuccess { assertion = id }
    }

    private func observe() {
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (FullScreenPlayer) -> Void) {
            tokens.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self { action(self) } } }))
        }
        on(.default, NSWindow.didResignKeyNotification) { player in
            guard let window = player.window, !window.isKeyWindow, MonotonicClock.now() - player.openedAt > 0.5 else { return }
            // On a second display you may want to go on working beside it.
            if NSScreen.screens.count < 2 || player.state.isSaver { player.close() } else {
                window.level = .normal
                player.report()
            }
        }
        on(.default, NSWindow.didBecomeKeyNotification) { player in
            guard let window = player.window, window.isKeyWindow, window.level != player.level else { return }
            window.level = player.level
            player.report()
        }
        on(.default, NSApplication.didChangeScreenParametersNotification) { $0.fit() }
        on(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification) { $0.report() }
    }

    private func fit() {
        guard let window else { return }
        guard let screen = window.screen else { return close(animated: false) }
        window.setFrame(screen.frame, display: true)
        report()
    }

    private func report() { onChange?(window.flatMap { $0.isOnActiveSpace && $0.level != .normal ? $0.screen?.displayID : nil }) }

    /// Called by the media service with every change.
    func update() {
        guard window != nil else { return }
        if media.current == nil { return close() }
        guard state.isSaver, media.current?.isPlaying == false else { return }
        // Not between two songs.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if let self, state.isSaver, media.current?.isPlaying != true { close() }
        }
    }

    private func moved() {
        // The window appearing under the pointer counts as a movement too; see `watchForLife`.
        guard !state.isSaver else { return }
        if state.isIdle { state.isIdle = false }
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: Self.restTime)
            guard let self, !Task.isCancelled, window?.isKeyWindow == true, NSEvent.pressedMouseButtons == 0 else { return }
            state.isIdle = true
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func pressed(_ event: NSEvent) -> Bool {
        if state.isSaver {
            close()
            return true
        }
        switch event.keyCode {
        case 53: close()
        case 49: if !event.isARepeat { media.send(.toggle) }
        case 124: if !event.isARepeat { media.skip(forward: true) }
        case 123: if !event.isARepeat { media.skip(forward: false) }
        default: return false
        }
        return true
    }
}

private final class PlayerWindow: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    /// Command-Q and Command-W mean the player here, and not Glance.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), ["q", "w"].contains(event.charactersIgnoringModifiers) else { return super.performKeyEquivalent(with: event) }
        performClose(nil)
        return true
    }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    /// Escape and Command-period arrive here when something in the window has the keyboard.
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    override func performClose(_ sender: Any?) { if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53) { _ = onKey?(event) } }
}

struct FullScreenPlayerView: View {
    let media: MediaService
    let state: FullScreenPlayer.State
    @State private var art: BackdropArt?

    var body: some View {
        GeometryReader { box in
            let side = min(box.size.height * 0.46, box.size.width * 0.42, 620), width = min(side * 1.12, box.size.width - 80)
            ZStack {
                Backdrop(art: art).ignoresSafeArea()
                if let source = media.current {
                    VStack(spacing: 0) {
                        cover(source, side: side)
                        names(source, width: width).padding(.top, 34)
                        VStack(spacing: 22) {
                            Scrubber(source: source, color: media.barColor, isLarge: true) { media.seek(to: $0) }.frame(width: width)
                            controls(source).frame(width: width)
                        }
                        .padding(.top, 26)
                        .opacity(state.isIdle ? 0 : 1)
                        .allowsHitTesting(!state.isIdle)
                    }
                    // Without the controls, the rest moves to the middle.
                    .offset(y: state.isIdle ? 62 : 8)
                }
                corners.opacity(state.isIdle ? 0 : 1)
            }
            .frame(width: box.size.width, height: box.size.height)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(.spring(duration: 0.7, bounce: 0.12), value: state.isIdle)
        .onContinuousHover { if case .active = $0 { state.onMove?() } }
        .contextMenu { Button("Leave Full Screen") { state.onClose?() } }
        .task(id: media.cover?.name) { art = if let image = media.cover?.image { await BackdropArt.make(from: image) } else { await BackdropArt.make(from: Self.plain) } }
    }

    private func cover(_ source: MediaSource, side: CGFloat) -> some View {
        ZStack {
            if let cover = media.cover {
                Image(decorative: cover.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill).frame(width: side, height: side).id(cover.name)
                    .transition(.asymmetric(insertion: .offset(x: side * media.direction), removal: .offset(x: -side * media.direction)))
            } else {
                ZStack {
                    Color.white.opacity(0.1)
                    Image(systemName: "music.note").font(.system(size: side * 0.3)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.045, style: .continuous))
        .modifier(Resting(isPlaying: source.isPlaying))
        .shadow(color: .black.opacity(source.isPlaying ? 0.45 : 0.25), radius: 50, y: 26)
        .scaleEffect(state.isIdle && source.isPlaying ? 1.07 : 1)
        // It comes out of the notch.
        .scaleEffect(state.isShown || Springs.reduceMotion ? 1 : 0.12, anchor: .top)
        .offset(y: state.isShown || Springs.reduceMotion ? 0 : -side * 0.55)
        .animation(.spring(duration: 0.6, bounce: 0.16), value: state.isShown)
        .animation(.spring(duration: 0.55, bounce: 0), value: media.cover?.name)
        .accessibilityHidden(true)
    }

    private func names(_ source: MediaSource, width: CGFloat) -> some View {
        ZStack {
            VStack(spacing: 5) {
                MarqueeText(text: source.title.isEmpty ? source.name : source.title, font: .systemFont(ofSize: 32, weight: .bold), isCentered: true)
                MarqueeText(text: source.artist.isEmpty ? source.name : source.artist, font: .systemFont(ofSize: 20, weight: .medium), color: CGColor(gray: 1, alpha: 0.72), isCentered: true)
            }
            .id(source.title + source.artist)
            .transition(.asymmetric(insertion: .offset(x: 60 * media.direction).combined(with: .opacity), removal: .offset(x: -60 * media.direction).combined(with: .opacity)))
        }
        .frame(width: width + 80)
        .animation(.spring(duration: 0.5, bounce: 0.1), value: source.title + source.artist)
    }

    private func controls(_ source: MediaSource) -> some View {
        HStack {
            OptionButton(media: media, size: 20, isLarge: true)
            Spacer()
            ControlButton(symbol: "backward.fill", size: 30, title: "Previous", isOn: source.accepts(.previous), isLarge: true, pulse: media.previousPresses) { media.send(.previous) }
            Spacer()
            ControlButton(symbol: source.isPlaying ? "pause.fill" : "play.fill", size: 46, title: source.isPlaying ? "Pause" : "Play", isLarge: true) { media.send(.toggle) }
            Spacer()
            ControlButton(symbol: "forward.fill", size: 30, title: "Next", isOn: source.accepts(.next), isLarge: true, pulse: media.nextPresses) { media.send(.next) }
            Spacer()
            ControlButton(symbol: "hifispeaker.fill", size: 20, title: "Output", isDim: true, isLarge: true) { state.showOutputs?() }
        }
    }

    private var corners: some View {
        HStack(alignment: .top) {
            TimelineView(.everyMinute) { Text($0.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute()) }
                .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
            Spacer()
            HStack(spacing: 10) {
                CornerButton(symbol: "cup.and.saucer.fill", title: "Keep awake", isOn: state.isKeptAwake) { state.onKeepAwake?(!state.isKeptAwake) }
                CornerButton(symbol: "xmark", title: "Close") { state.onClose?() }
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// For songs without a cover.
    static let plain: CGImage = {
        let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [NSColor(hue: 0.62, saturation: 0.6, brightness: 0.6, alpha: 1).cgColor, NSColor(hue: 0.8, saturation: 0.55, brightness: 0.45, alpha: 1).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: nil) { context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 32, y: 32), options: []) }
        return context.makeImage()!
    }()
}

private struct CornerButton: View {
    let symbol: String, title: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(isOn ? .black : .white.opacity(0.9))
                .frame(width: 38, height: 38).background(isOn ? AnyShapeStyle(.yellow) : AnyShapeStyle(.white.opacity(0.16)), in: .circle).contentShape(.circle)
        }
        .buttonStyle(PressedStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}
