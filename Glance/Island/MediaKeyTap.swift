import AppKit
import GlanceCore
import os

/// Receives the volume, brightness and keyboard light keys before macOS does, so that
/// only Glance answers them.
///
/// An active event tap sits in the path of input, which makes it the one part of the
/// island that could do harm: other developers report a frozen keyboard and pointer
/// when a tap loses its permission while it runs. So:
/// - It asks for system-defined events only. Ordinary typing never passes through it.
/// - It runs on a thread of its own, and its callback does nothing but read one event.
/// - It stops as soon as the permission is gone, see `watchPermission`.
/// - macOS switches off a tap that stalls. Glance then removes it, tries again after
///   2 and 30 seconds, and after that leaves the keys to macOS.
final class MediaKeyTap {
    enum State: Equatable { case off, running, noPermission, gaveUp }

    var onPress: ((MediaKeyPress, KeyModifiers) -> Void)?
    var onStateChange: ((State) -> Void)?
    private(set) var state = State.off { didSet { if state != oldValue { onStateChange?(state) } } }

    private var worker: Worker?
    private var retries: [Duration] = []
    private var retry: Task<Void, Never>?
    private var permissionTimer: Timer?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private static let settingsApp = "com.apple.systempreferences"

    /// The levels Glance can change right now. Keys for anything else go on to macOS.
    var handled: Set<LevelKind> = [] {
        didSet {
            let now = handled
            worker?.handled.withLock { $0 = now }
        }
    }

    func start() {
        guard worker == nil else { return }
        retries = [.seconds(2), .seconds(30)]
        watchPermission()
        run()
    }

    func stop() {
        retry?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        permissionTimer?.invalidate()
        permissionTimer = nil
        worker?.stop()
        worker = nil
        state = .off
    }

    private func run() {
        couldPost = false
        guard isAllowed else { return state = .noPermission }
        couldPost = CGPreflightPostEventAccess()
        worker = Worker(handled: handled, onPress: { [weak self] press, modifiers in
            Task { @MainActor in self?.onPress?(press, modifiers) }
        }, onStall: { [weak self] in
            Task { @MainActor in self?.stalled() }
        })
        state = worker == nil ? .noPermission : .running
    }

    private func stalled() {
        worker?.stop()
        worker = nil
        guard !retries.isEmpty else {
            Log.app.error("media keys: stalled too often, leaving them to macOS")
            return state = .gaveUp
        }
        let wait = retries.removeFirst()
        Log.app.notice("media keys: stalled, trying again in \(wait)")
        retry = Task { [weak self] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { self?.run() }
        }
    }

    // MARK: Permission

    /// A second sign that the permission is gone. It may lag behind a permission that was
    /// just given, so it counts only if it was there when the tap started.
    private var couldPost = false
    private var isAllowed: Bool { AXIsProcessTrusted() && (!couldPost || CGPreflightPostEventAccess()) }

    /// The permission can only be taken away in System Settings. While that is open,
    /// it is checked every second; the rest of the time nothing needs checking.
    private func watchPermission() {
        let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.didLaunchApplicationNotification) { [weak self] in self?.followSettings() }
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { [weak self] in self?.followSettings() }
        // Sent when any app's Accessibility switch changes.
        observe(distributed, .init("com.apple.accessibility.api")) { [weak self] in self?.checkPermission() }
        followSettings()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { action() } }))
    }

    private func followSettings() {
        let isOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsApp).isEmpty
        if isOpen, permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkPermission() } }
        } else if !isOpen {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
        checkPermission()
    }

    private func checkPermission() {
        if !isAllowed {
            couldPost = false
            worker?.stop()
            worker = nil
            if state == .running { state = .noPermission }
        } else if state == .noPermission { run() }
    }
}

/// The tap, and which of its keys are Glance's.
nonisolated private final class Worker: Sendable {
    let handled: OSAllocatedUnfairLock<Set<LevelKind>>
    private let tap: EventTap

    init?(handled: Set<LevelKind>, onPress: @escaping @Sendable (MediaKeyPress, KeyModifiers) -> Void, onStall: @escaping @Sendable () -> Void) {
        let lock = OSAllocatedUnfairLock(initialState: handled)
        self.handled = lock
        guard let tap = EventTap(name: "media keys", types: [Int(NSEvent.EventType.systemDefined.rawValue)], receive: { _, event in
            Self.receive(event, handled: lock, onPress: onPress) ? .keep : .pass
        }, onStall: onStall) else { return nil }
        self.tap = tap
    }

    func stop() { tap.stop() }

    /// Returns whether Glance keeps the event for itself.
    private static func receive(_ event: CGEvent, handled: OSAllocatedUnfairLock<Set<LevelKind>>, onPress: @Sendable (MediaKeyPress, KeyModifiers) -> Void) -> Bool {
        guard let decoded = NSEvent(cgEvent: event), decoded.type == .systemDefined,
              let press = MediaKeyPress(subtype: Int(decoded.subtype.rawValue), data1: decoded.data1) else { return false }
        var modifiers: KeyModifiers = []
        for (flag, modifier) in [(CGEventFlags.maskShift, KeyModifiers.shift), (.maskAlternate, .option), (.maskCommand, .command), (.maskControl, .control)]
        where event.flags.contains(flag) { modifiers.insert(modifier) }
        guard LevelStep.isOurs(modifiers), handled.withLock({ $0.contains(press.key.level) }) else { return false }
        onPress(press, modifiers)
        return true
    }
}
