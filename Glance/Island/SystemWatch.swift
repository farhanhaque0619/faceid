import AppKit
import GlanceCore
import IOKit.ps
import os

/// What woke Glance up, counted so that checks can say where its time goes. An addition
/// per event, nothing more.
enum Wakeups {
    private(set) static var counts: [String: Int] = [:]
    static func note(_ cause: String) { counts[cause, default: 0] += 1 }
    static func reset() { counts = [:] }
}

/// Battery, charger and Low Power Mode, from notifications.
final class PowerMonitor {
    var onChange: ((BatteryWatch.State) -> Void)?
    var onLowPowerMode: ((Bool) -> Void)?
    private var source: CFRunLoopSource?
    private var token: (any NSObjectProtocol)?
    private var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    /// `nil` on a Mac without a battery.
    static func read() -> BatteryWatch.State? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        for item in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
            guard let power = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  power[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let current = power[kIOPSCurrentCapacityKey] as? Int,
                  let full = power[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            let isCharging = power[kIOPSIsChargingKey] as? Bool ?? false, minutes = power[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            return BatteryWatch.State(
                percentage: min(100, current * 100 / full), isPluggedIn: power[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                isCharging: isCharging, minutesLeft: minutes.flatMap { $0 > 0 ? $0 : nil }
            )
        }
        return nil
    }

    func start() {
        guard source == nil else { return }
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { if let state = PowerMonitor.read() { monitor.onChange?(state) } }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        token = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, ProcessInfo.processInfo.isLowPowerModeEnabled != self.isLowPower else { return }
                self.isLowPower.toggle()
                self.onLowPowerMode?(self.isLowPower)
            }
        }
        if let state = Self.read() { onChange?(state) }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
    }
}

/// Which displays show a full-screen app. There is no public way to ask; without the
/// private function, the island simply stays visible.
enum FullScreen {
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let functions: (Connection, CopySpaces)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let connection = dlsym(library, "SLSMainConnectionID"), let copy = dlsym(library, "SLSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self), unsafeBitCast(copy, to: CopySpaces.self))
    }()
    private static let fullScreenSpace = 4

    static func displays() -> Set<CGDirectDisplayID> {
        guard let (connection, copy) = functions, let spaces = copy(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let busy = spaces.filter { ($0["Current Space"] as? [String: Any])?["type"] as? Int == fullScreenSpace }.compactMap { $0["Display Identifier"] as? String }
        return Set(NSScreen.screens.compactMap(\.displayID).filter { id in
            // One shared set of spaces for all displays is called "Main".
            busy.contains("Main") || CGDisplayCreateUUIDFromDisplayID(id).map { busy.contains(CFUUIDCreateString(nil, $0.takeRetainedValue()) as String) } ?? false
        })
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}

/// Other apps that draw in the notch. Two at once would cover each other and both answer the keys.
final class NotchRivals {
    var onChange: (() -> Void)?
    /// The app that has the notch now.
    private(set) var running: NSRunningApplication?
    private var observation: NSKeyValueObservation?

    static let known: Set<String> = [
        "com.henrikruscon.Alcove", "theboringteam.boringnotch", "lo.cafe.NotchNook", "com.Ebullioscopic.Atoll",
        // Glance itself, for the tools in this project. The app never runs twice.
        "dev.glance.mac",
    ]
    private let known: Set<String>

    init(known: Set<String> = NotchRivals.known) {
        self.known = known
        find()
        // Launch notifications leave out apps without a Dock icon, which all of these are.
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.find() } }
        }
    }

    private func find() {
        Wakeups.note("apps opened or quit")
        let found = NSWorkspace.shared.runningApplications.first { !$0.isTerminated && $0.processIdentifier != getpid() && known.contains($0.bundleIdentifier ?? "") }
        guard found != running else { return }
        running = found
        onChange?()
    }
}

/// Makes sure a hang can't leave anything on the lock screen.
///
/// While Glance shows something there, a separate thread asks the main thread for a
/// sign of life every second. Without one for a few seconds it ends the process. The
/// system then removes its windows, whatever state they were in. Nothing runs while
/// the Mac is unlocked.
nonisolated final class LockScreenWatchdog: Sendable {
    /// Long enough for a slow wake, when everything starts at once.
    static let limit: TimeInterval = 8
    private let timer = OSAllocatedUnfairLock<(any DispatchSourceTimer)?>(uncheckedState: nil)
    private let lastSign = OSAllocatedUnfairLock(initialState: 0.0)
    private let giveUp: @Sendable () -> Void

    init(giveUp: @escaping @Sendable () -> Void = {
        Log.app.fault("not responding at the lock screen, quitting")
        _exit(EX_SOFTWARE)
    }) { self.giveUp = giveUp }

    func start() {
        // Uptime stands still while the Mac sleeps, so waking up isn't taken for a hang.
        let now = ProcessInfo.processInfo.systemUptime
        lastSign.withLock { $0 = now }
        let new = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Glance watchdog", qos: .userInitiated))
        new.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        new.setEventHandler { [self] in
            if ProcessInfo.processInfo.systemUptime - lastSign.withLock({ $0 }) > Self.limit { return giveUp() }
            DispatchQueue.main.async { [self] in lastSign.withLock { $0 = ProcessInfo.processInfo.systemUptime } }
        }
        timer.withLockUnchecked { old in
            old?.cancel()
            old = new
        }
        new.activate()
    }

    func stop() {
        timer.withLockUnchecked { old in
            old?.cancel()
            old = nil
        }
    }
}
