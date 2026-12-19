import AppKit
import GlanceCore

/// Places the island on the right display, keeps it visible on the lock screen,
/// and turns hovering into a retry.
///
/// While nothing is happening there is no window at all. On the lock screen the
/// resting island is a still picture, so it costs nothing either.
final class NotchController {
    /// Hovered long enough to mean it.
    var onRetry: (() -> Void)?

    private let settings: SettingsStore
    private let view = IslandView(frame: CGRect(origin: .zero, size: IslandView.size))
    private lazy var panel = OverlayPanel(size: IslandView.size, level: Int(CGShieldingWindowLevel()) + 1, content: view)
    private var isLocked = false
    private var isShowing = false
    private var returning: Task<Void, Never>?
    private var dwell: Task<Void, Never>?
    private var token: (any NSObjectProtocol)?

    private static let successTime: Duration = .milliseconds(850)
    private static let failureTime: Duration = .milliseconds(2200)
    /// Long enough for the closing spring to settle before the window goes.
    private static let closingTime: Duration = .milliseconds(650)
    /// Brushing past the notch isn't a request.
    private static let hoverDwell: Duration = .milliseconds(220)

    init(settings: SettingsStore) {
        self.settings = settings
        view.onHover = { [weak self] in self?.hover($0) }
        token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.placeIfShowing() } }
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        dwell?.cancel()
        if isShowing { panel.setOnLockScreen(locked) }
        updateMouse()
    }

    /// With animations off this still delivers haptics, and draws nothing.
    func show(_ phase: NotchPhase) {
        returning?.cancel()
        feel(phase)
        guard settings.values.showNotch else { return remove() }
        guard phase != .hidden || isShowing else { return }
        present()
        view.style = settings.values.notchStyle
        view.fit = settings.values.notchSize
        view.show(phase)
        updateMouse()
        view.updateTrackingAreas()
        announce(phase)

        switch phase {
        case .success: settle(after: Self.successTime)
        case .failure: settle(after: Self.failureTime)
        case .hidden: returning = after(Self.closingTime) { $0.remove() }
        default: break
        }
    }

    /// Plays a whole scan without a camera, for Settings and onboarding.
    func preview() {
        guard !isLocked else { return }
        returning?.cancel()
        Task {
            for (phase, time) in [(NotchPhase.looking, 1500), (.comparing, 500), (.awaitingLiveness, 1300), (.unlocking, 350)] {
                show(phase)
                try? await Task.sleep(for: .milliseconds(time))
                if isLocked { return }
            }
            show(.success)
        }
    }

    private func settle(after time: Duration) {
        returning = after(time) { $0.show($0.isLocked ? .resting : .hidden) }
    }

    private func after(_ time: Duration, _ action: @escaping (NotchController) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: time)
            if let self, !Task.isCancelled { action(self) }
        }
    }

    // MARK: Window

    private func present() {
        place()
        guard !isShowing else { return }
        isShowing = true
        panel.present(onLockScreen: isLocked)
        // Draw once before the first animation, so it starts from a frame that was really shown.
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    private func remove() {
        guard isShowing else { return }
        isShowing = false
        view.show(.hidden)
        panel.dismiss()
    }

    private func place() {
        // The display with the notch if there is one, otherwise the one with the menu bar.
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else { return }
        view.anchor = IslandAnchor(screen: screen)
        panel.setFrameOrigin(CGPoint(x: (screen.frame.midX - IslandView.size.width / 2).rounded(), y: screen.frame.maxY - IslandView.size.height))
    }

    private func placeIfShowing() { if isShowing { place() } }

    /// The panel takes the pointer only on the lock screen. In a normal session it
    /// would otherwise swallow clicks meant for the menu bar beneath it.
    private func updateMouse() { panel.ignoresMouseEvents = !isLocked }

    // MARK: Hover, haptics, VoiceOver

    private func hover(_ inside: Bool) {
        dwell?.cancel()
        view.setHovered(inside && view.phase == .resting)
        guard inside, view.phase == .resting else { return }
        tap(.alignment)
        dwell = after(Self.hoverDwell) {
            $0.view.setHovered(false)
            $0.onRetry?()
        }
    }

    private func feel(_ phase: NotchPhase) {
        switch phase {
        case .success: tap(.levelChange)
        case .failure: tap(.generic)
        default: break
        }
    }

    private func tap(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard settings.values.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func announce(_ phase: NotchPhase) {
        guard phase != .hidden, phase != .resting, NSWorkspace.shared.isVoiceOverEnabled, let text = view.accessibilityLabel() else { return }
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}
