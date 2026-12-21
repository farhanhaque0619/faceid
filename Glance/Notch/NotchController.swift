import AppKit
import GlanceCore
import SwiftUI

/// Runs the notch: asks the arbiter what to show, draws it on the right displays and
/// turns the pointer into requests.
///
/// With the Dynamic Island off and no scan going on there is no window at all. Still
/// pictures cost nothing, so neither does the notch while it waits.
final class NotchController {
    /// Hovered at the lock screen long enough to mean it.
    var onRetry: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    /// Both from what is playing.
    var mediaMenu: (() -> NSMenu?)?
    var onSkip: ((_ forward: Bool) -> Void)?
    /// What the right-click menu offers besides the media source.
    var actions: (() -> [NSMenuItem])?
    /// Someone reacted to a timer that went off, by opening the island or by swiping it away.
    var onAcknowledge: ((_ isDismissed: Bool) -> Void)?
    let pages = IslandPagesModel()

    private let settings: SettingsStore
    private let watchdog: LockScreenWatchdog
    private var arbiter = IslandArbiter()
    private var surfaces: [CGDirectDisplayID: IslandSurface] = [:]
    /// Where the opened page is, and which display a brightness key changed.
    private var openDisplay: CGDirectDisplayID?
    private var affectedDisplay: CGDirectDisplayID?
    private var returning: Task<Void, Never>?
    private var dwell: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var tokens: [(NotificationCenter, any NSObjectProtocol)] = []
    private var isDisplayAwake = true
    private var isMenuOpen = false
    private var cover: MediaCover?

    private static let successTime: Duration = .milliseconds(850)
    private static let failureTime: Duration = .milliseconds(2200)
    /// Brushing past the notch isn't a request for a scan.
    private static let retryDwell: Duration = .milliseconds(220)
    /// Leaving for a moment doesn't close it.
    private static let closeDelay: Duration = .milliseconds(160)

    init(settings: SettingsStore, watchdog: LockScreenWatchdog = LockScreenWatchdog()) {
        self.settings = settings
        self.watchdog = watchdog
        let workspace = NSWorkspace.shared.notificationCenter
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.screensChanged() }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.spacesChanged() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.setDisplayAwake(false) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.setDisplayAwake(true) }
        observe(.default, NSMenu.didBeginTrackingNotification) { $0.isMenuOpen = true }
        observe(.default, NSMenu.didEndTrackingNotification) { $0.isMenuOpen = false }
        arbiter.isEnabled = settings.values.island.isOn
        pages.onTurn = { [weak self] page in
            self?.arbiter.turn(to: page)
            self?.render()
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (NotchController) -> Void) {
        tokens.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }))
    }

    // MARK: Face unlock

    /// With animations off this still delivers haptics, and draws nothing.
    func show(_ phase: NotchPhase) {
        returning?.cancel()
        feel(phase)
        let shown = settings.values.showNotch ? phase : .hidden
        arbiter.scan = shown
        render()
        announce(phase)
        switch phase {
        case .success: settle(after: Self.successTime)
        case .failure: settle(after: Self.failureTime)
        default: break
        }
    }

    private func settle(after time: Duration) {
        returning = after(time) { $0.show($0.arbiter.isLocked ? .resting : .hidden) }
    }

    func setLocked(_ locked: Bool) {
        arbiter.isLocked = locked
        arbiter.clear()
        dwell?.cancel()
        for surface in surfaces.values { surface.setOnLockScreen(locked) }
        render()
    }

    /// Plays a whole scan without a camera, for Settings and onboarding.
    func preview() {
        guard !arbiter.isLocked else { return }
        returning?.cancel()
        Task {
            for (phase, time) in [(NotchPhase.looking, 1500), (.comparing, 500), (.awaitingLiveness, 1300), (.unlocking, 350)] {
                show(phase)
                try? await Task.sleep(for: .milliseconds(time))
                if arbiter.isLocked { return }
            }
            show(.success)
        }
    }

    // MARK: Island

    /// `isSuspended`: another notch app is running.
    func update(isSuspended: Bool) {
        arbiter.isSuspended = isSuspended
        arbiter.isEnabled = settings.values.island.isOn
        if isSuspended || !arbiter.isEnabled { arbiter.clear() }
        syncPages()
        for surface in surfaces.values { surface.configure(settings.values) }
        screensChanged()
    }

    func show(_ reading: LevelReading, on display: CGDirectDisplayID? = nil, overshoot: Double = 0) {
        affectedDisplay = display
        arbiter.show(reading, for: settings.values.island[reading.kind].duration, at: MonotonicClock.now())
        pages.levels[reading.kind] = reading
        render()
        if overshoot != 0 { for surface in surfaces.values { surface.view.kick(by: overshoot) } }
    }

    func post(_ notice: IslandNotice, for duration: TimeInterval) {
        arbiter.post(notice, for: duration, at: MonotonicClock.now())
        render()
    }

    func update(media glance: MediaGlance?, cover: MediaCover?, opensFirst: Bool) {
        let options = settings.values.island.media
        self.cover = cover
        for surface in surfaces.values { surface.view.cover = cover }
        arbiter.update(
            media: glance, opensFirst: opensFirst, showsBesideNotch: options.showsBesideNotch, lingers: options.lingers,
            peeks: options.peeks ? options.peekDuration : nil, at: MonotonicClock.now()
        )
        syncPages()
        render()
    }

    func update(timer: CountdownTimer?) {
        arbiter.timer = timer
        syncPages()
        render()
    }

    /// The full-screen player covers this display, so only levels and notices show there.
    var coveredDisplay: CGDirectDisplayID? { didSet { if coveredDisplay != oldValue { render() } } }
    /// Something else of Glance is on the lock screen, and the watchdog has to know.
    var hasLockScreenPlayer = false { didSet { guardLockScreen() } }

    private func syncPages() {
        arbiter.showsTimerPage = settings.values.island.showsTimerPage
        if pages.pages != arbiter.pages { pages.pages = arbiter.pages }
    }

    func update(devices: [DeviceBattery]) {
        guard pages.devices != devices else { return }
        pages.devices = devices
        for surface in surfaces.values { surface.view.isDatePageCompact = devices.isEmpty }
    }

    var isOpen: Bool { arbiter.openPage != nil }

    func update(isMuted: Bool, isInUse: Bool) {
        (arbiter.showsMuted, arbiter.isMicrophoneInUse) = (isMuted && settings.values.island.showsMutedMicrophone, isInUse)
        render()
    }

    /// A key opens it without the pointer, so it closes by itself if the pointer doesn't come.
    private static let summonedTime: Duration = .seconds(8)
    func toggle() {
        if isOpen { return close() }
        let island = islandDisplays(), pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }?.displayID
        guard let display = pointer.flatMap({ island.contains($0) ? $0 : nil }) ?? NSScreen.screens.compactMap(\.displayID).first(where: island.contains) else { return }
        arbiter.isSummoned = true
        open(on: display)
        guard isOpen else { return arbiter.isSummoned = false }
        dwell?.cancel()
        dwell = after(Self.summonedTime) { if $0.surfaces[display]?.view.isPointerInside != true { $0.close() } }
    }

    private func open(on display: CGDirectDisplayID) {
        guard arbiter.openPage == nil else { return }
        pages.onOpen?()
        openDisplay = display
        arbiter.open()
        guard arbiter.openPage != nil else { return }
        onAcknowledge?(false)
        tap(.alignment)
        render()
    }

    private func close() {
        guard arbiter.openPage != nil else { return }
        arbiter.close()
        render()
    }

    // MARK: Drawing

    private var wasOpen = false
    private func render() {
        Wakeups.note("notch")
        let now = MonotonicClock.now()
        arbiter.advance(to: now)
        if wasOpen, arbiter.openPage == nil { pages.onClose?() }
        wasOpen = arbiter.openPage != nil
        let island = islandDisplays(), scanDisplay = scanScreen?.displayID
        for id in Set(surfaces.keys).union(island).union([scanDisplay].compactMap { $0 }) {
            let scene = scene(for: id, island: island, scanDisplay: scanDisplay, at: now)
            guard let surface = surfaces[id] ?? (scene == .hidden ? nil : makeSurface(id)) else { continue }
            surface.show(scene, onLockScreen: arbiter.isLocked)
        }
        expiry?.cancel()
        if let next = arbiter.nextChange { expiry = after(.seconds(max(0, next - now))) { $0.render() } }
        guardLockScreen()
    }

    private func scene(for id: CGDirectDisplayID, island: Set<CGDirectDisplayID>, scanDisplay: CGDirectDisplayID?, at now: TimeInterval) -> IslandScene {
        if arbiter.scan != .hidden { return id == scanDisplay ? arbiter.scene(at: now) : .hidden }
        guard island.contains(id) else { return .hidden }
        let isTucked = id == coveredDisplay || (settings.values.island.hidesInFullScreen && surfaces[id]?.isTucked == true)
        let scene = arbiter.scene(at: now, isTucked: isTucked), resting = isTucked ? IslandScene.hidden : .idle
        // Under the full-screen player there is nothing to be reminded of.
        if id == coveredDisplay, case .status = scene { return .hidden }
        switch scene {
        case .page where id != openDisplay: return resting
        // With several islands, only the display that changed says so.
        case .level where affectedDisplay.map { $0 != id && island.contains($0) } ?? false: return resting
        default: return scene
        }
    }

    private func islandDisplays() -> Set<CGDirectDisplayID> {
        guard arbiter.isEnabled, !arbiter.isSuspended else { return [] }
        let screens = NSScreen.screens
        switch settings.values.island.displays {
        case .all: return Set(screens.compactMap(\.displayID))
        case .main: return Set([screens.first?.displayID].compactMap { $0 })
        case .builtIn:
            let builtIn = screens.compactMap(\.displayID).filter { CGDisplayIsBuiltin($0) != 0 }
            return builtIn.isEmpty ? Set([screens.first?.displayID].compactMap { $0 }) : Set(builtIn)
        }
    }

    /// The display with the notch if there is one, otherwise the one with the menu bar.
    private var scanScreen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first }

    private func makeSurface(_ id: CGDirectDisplayID) -> IslandSurface? {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == id }) else { return nil }
        let surface = IslandSurface(displayID: id), view = surface.view
        surface.configure(settings.values)
        surface.place(on: screen, preferences: settings.values.island)
        surface.isTucked = FullScreen.displays().contains(id)
        view.cover = cover
        view.isDatePageCompact = pages.devices.isEmpty
        view.makePage = { [pages] page, metrics in AnyView(IslandPageView(page: page, model: pages, metrics: metrics)) }
        view.onHover = { [weak self, weak view] in if let view { self?.hover($0, view, id) } }
        view.onClick = { [weak self] in
            guard let self else { return }
            // A click on "Time's Up" is an answer to it.
            if arbiter.timer?.isFinished == true, arbiter.openPage != .timer { onAcknowledge?(true) } else { open(on: id) }
        }
        view.onSwipe = { [weak self, weak view] in if let view { self?.swipe($0, view, id) } }
        view.menu = makeMenu()
        surfaces[id] = surface
        return surface
    }

    private func screensChanged() {
        let screens = NSScreen.screens
        for (id, surface) in surfaces {
            if let screen = screens.first(where: { $0.displayID == id }) {
                surface.place(on: screen, preferences: settings.values.island)
            } else {
                surface.remove()
                surfaces[id] = nil
            }
        }
        spacesChanged()
    }

    private func spacesChanged() {
        Wakeups.note("desktops or screens")
        let busy = FullScreen.displays()
        for (id, surface) in surfaces { surface.isTucked = busy.contains(id) }
        render()
    }

    private func setDisplayAwake(_ awake: Bool) {
        isDisplayAwake = awake
        guardLockScreen()
    }

    private var isGuarding = false
    private func guardLockScreen() {
        let needed = arbiter.isLocked && isDisplayAwake && (hasLockScreenPlayer || surfaces.values.contains { $0.isPresented })
        guard needed != isGuarding else { return }
        isGuarding = needed
        if needed { watchdog.start() } else { watchdog.stop() }
    }

    private func after(_ time: Duration, _ action: @escaping (NotchController) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: time)
            if let self, !Task.isCancelled { action(self) }
        }
    }

    // MARK: Pointer

    private func hover(_ inside: Bool, _ view: IslandView, _ id: CGDirectDisplayID) {
        dwell?.cancel()
        if arbiter.scan != .hidden {
            view.setHovered(inside && arbiter.scan == .resting)
            guard inside, arbiter.scan == .resting else { return }
            tap(.alignment)
            dwell = after(Self.retryDwell) {
                view.setHovered(false)
                $0.onRetry?()
            }
        } else if inside {
            let island = settings.values.island
            if island.opensOnHover { dwell = after(.seconds(island.hoverDelay)) { $0.open(on: id) } } else { view.setHovered(true) }
        } else {
            view.setHovered(false)
            closeSoon()
        }
    }

    private func closeSoon() {
        dwell = after(Self.closeDelay) {
            // A slider that is being dragged keeps the island open, and so does a menu.
            if NSEvent.pressedMouseButtons != 0 || $0.isMenuOpen { $0.closeSoon() } else { $0.close() }
        }
    }

    private func swipe(_ action: SwipeTracker.Action, _ view: IslandView, _ id: CGDirectDisplayID) {
        switch action {
        case .open: open(on: id)
        case .close: close()
        case .dismiss:
            if arbiter.timer?.isFinished == true { return onAcknowledge?(true) ?? () }
            arbiter.dismissNotice(at: MonotonicClock.now())
            render()
        case .next, .previous:
            let step = action == .next ? 1 : -1
            pages.onOpen?()
            if arbiter.turnPage(by: step) { render() } else { view.bump(step) }
            tap(.alignment)
        case .nextSong, .previousSong:
            view.nudge(action == .nextSong ? 1 : -1)
            onSkip?(action == .nextSong)
            tap(.alignment)
        }
    }

    // MARK: Three fingers

    func swipe(_ direction: FingerSwipe.Direction) {
        guard arbiter.openPage != nil, let openDisplay, let view = surfaces[openDisplay]?.view else { return }
        swipe((direction == .left) != settings.values.island.naturalSwipes ? .next : .previous, view, openDisplay)
    }

    func cancelTwoFingerSwipe() { for surface in surfaces.values { surface.view.cancelSwipe() } }

    private lazy var menuFiller = MenuFiller { [weak self] menu in self?.fill(menu) }
    private final class MenuFiller: NSObject, NSMenuDelegate {
        let fill: (NSMenu) -> Void
        init(_ fill: @escaping (NSMenu) -> Void) { self.fill = fill }
        func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = menuFiller
        return menu
    }

    private func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Glance \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")", action: nil, keyEquivalent: "")
        if let sources = mediaMenu?() {
            let item = NSMenuItem(title: "Default Media Source", action: nil, keyEquivalent: "")
            item.submenu = sources
            menu.addItem(item)
        }
        for item in actions?() ?? [] { menu.addItem(item) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.running("Settings…") { [weak self] in self?.onOpenSettings?() })
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.running("Quit Glance") { NSApp.terminate(nil) })
    }

    // MARK: Haptics, VoiceOver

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
        guard phase != .hidden, phase != .resting, NSWorkspace.shared.isVoiceOverEnabled, let id = scanScreen?.displayID,
              let surface = surfaces[id], let text = surface.view.accessibilityLabel() else { return }
        surface.announce(text)
    }
}
