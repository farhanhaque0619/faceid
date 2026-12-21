import AppKit
import GlanceCore

/// One display's island: its window, its view and whether it is on screen.
final class IslandSurface {
    let displayID: CGDirectDisplayID
    let view = IslandView(frame: CGRect(origin: .zero, size: IslandView.size))
    /// A full-screen app covers this display.
    var isTucked = false
    private(set) var isPresented = false
    private var removal: Task<Void, Never>?

    /// Above the menu bar and, next to the system's own windows, in front.
    private lazy var panel = OverlayPanel(size: IslandView.size, level: Int(CGShieldingWindowLevel()) + 1, content: view, isInteractive: true)
    /// Long enough for the closing spring to settle before the window goes.
    private static let closingTime: Duration = .milliseconds(650)

    init(displayID: CGDirectDisplayID) { self.displayID = displayID }

    func configure(_ settings: Preferences) {
        view.style = settings.notchStyle
        view.fit = settings.notchSize
        view.preferences = settings.island
        hidesInMissionControl = settings.island.isOn && settings.island.hidesInMissionControl
        updateVisibility(onLockScreen: isOnLockScreen)
        panel.sharingType = settings.island.hidesFromCapture ? .none : .readOnly
    }

    private var hidesInMissionControl = false
    private var isOnLockScreen = false

    /// On the lock screen the window always has the plain mode. Nothing may hide it there by itself.
    private func updateVisibility(onLockScreen: Bool) {
        isOnLockScreen = onLockScreen
        let mode: NSWindow.CollectionBehavior = hidesInMissionControl && !onLockScreen ? .transient : .stationary
        let wanted: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, mode]
        if panel.collectionBehavior != wanted { panel.collectionBehavior = wanted }
    }

    func place(on screen: NSScreen, preferences: IslandPreferences) {
        view.anchor = IslandAnchor(screen: screen, preferences: preferences)
        panel.setFrameOrigin(CGPoint(x: (screen.frame.midX - IslandView.size.width / 2).rounded(), y: screen.frame.maxY - IslandView.size.height))
    }

    func show(_ scene: IslandScene, onLockScreen: Bool) {
        if scene == .hidden {
            view.show(.hidden)
            guard isPresented, removal == nil else { return }
            removal = Task { [weak self] in
                try? await Task.sleep(for: Self.closingTime)
                if !Task.isCancelled { self?.remove() }
            }
            return
        }
        removal?.cancel()
        removal = nil
        if !isPresented {
            isPresented = true
            updateVisibility(onLockScreen: onLockScreen)
            panel.present(onLockScreen: onLockScreen)
            // Draw once before the first animation, so it starts from a frame that was really shown.
            panel.displayIfNeeded()
            CATransaction.flush()
        }
        view.show(scene)
    }

    func setOnLockScreen(_ locked: Bool) {
        updateVisibility(onLockScreen: locked)
        if isPresented { panel.setOnLockScreen(locked) }
    }

    func remove() {
        removal?.cancel()
        removal = nil
        guard isPresented else { return }
        isPresented = false
        view.show(.hidden)
        panel.dismiss()
    }

    func announce(_ text: String) {
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}
