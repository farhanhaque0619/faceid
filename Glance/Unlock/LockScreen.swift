import AppKit
import CoreGraphics
import GlanceCore
import os

/// The window server's own answer to "is this session locked?". This, not any
/// notification, is what the security gates rely on: every process can post
/// `com.apple.screenIsLocked`.
nonisolated enum LockScreen {
    struct State: Sendable {
        var isLocked: Bool
        var isOnConsole: Bool
    }

    /// `nil` when the window server gives no usable answer. "Don't know" must
    /// never be mistaken for "unlocked": that would end a lock appearance and
    /// hand out a second attempt.
    static func state() -> State? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let isOnConsole = session["kCGSSessionOnConsoleKey"] as? Bool else { return nil }
        // The key exists only while the screen is locked.
        return State(isLocked: session["CGSSessionScreenIsLocked"] as? Bool ?? false, isOnConsole: isOnConsole)
    }

    /// Asked of the system each time: wake messages can be forged by any process.
    static var isDisplayAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    /// Seconds since any hardware key press. Doesn't reveal which key.
    static var secondsSinceLastKeyDown: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    }

    /// Locks the screen, for the onboarding test. The login framework call is
    /// private, so fall back to turning the display off, which also locks on
    /// Macs set to require a password.
    static func lockNow() {
        typealias Lock = @convention(c) () -> Int32
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: Lock.self)()
            return
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        try? process.run()
    }
}

/// Answers "is the lock screen still up?" before each keystroke, from two
/// independent signals. The session record is authoritative but lags a real
/// unlock slightly; the notifications are immediate but spoofable, so they may
/// only ever stop typing, never permit it.
nonisolated struct LockWatch: Sendable {
    private static let unlockSignals = OSAllocatedUnfairLock(initialState: UInt64(0))
    private let start: UInt64

    static func noteUnlockSignal() { unlockSignals.withLock { $0 &+= 1 } }

    /// Begin watching before the password is even decrypted.
    init() { start = Self.unlockSignals.withLock { $0 } }

    func isStillLocked() -> Bool {
        guard Self.unlockSignals.withLock({ $0 }) == start else { return false }
        guard let state = LockScreen.state() else { return false }
        return state.isLocked && state.isOnConsole
    }
}

enum SystemEvent: Sendable {
    case locked, unlocked, willSleep, displaySlept, woke, sessionLeft, sessionReturned
}

/// Turns system notifications into events. Purely event-driven: nothing runs
/// between notifications, which is why the idle cost is effectively zero.
final class SystemEvents {
    private var tokens: [(NotificationCenter, any NSObjectProtocol)] = []
    private let handler: (SystemEvent) -> Void

    init(handler: @escaping (SystemEvent) -> Void) {
        self.handler = handler
        let distributed = DistributedNotificationCenter.default(), workspace = NSWorkspace.shared.notificationCenter
        observe(distributed, "com.apple.screenIsLocked", .locked)
        observe(distributed, "com.apple.screenIsUnlocked", .unlocked)
        observe(distributed, "com.apple.screensaver.didstop", .woke)
        observe(workspace, NSWorkspace.willSleepNotification.rawValue, .willSleep)
        observe(workspace, NSWorkspace.screensDidSleepNotification.rawValue, .displaySlept)
        observe(workspace, NSWorkspace.didWakeNotification.rawValue, .woke)
        observe(workspace, NSWorkspace.screensDidWakeNotification.rawValue, .woke)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification.rawValue, .sessionLeft)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, .sessionReturned)
        // These arrive a few milliseconds before `screenIsUnlocked`, off the main
        // queue, so typing in progress stops as early as possible.
        for name in ["com.apple.screenIsUnlocked", "com.apple.screenLockUIIsHidden", "com.apple.shieldWindowLowered"] {
            tokens.append((distributed, distributed.addObserver(forName: .init(name), object: nil, queue: nil) { _ in
                LockWatch.noteUnlockSignal()
            }))
        }
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ event: SystemEvent) {
        tokens.append((center, center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handler(event) }
        }))
    }
}
