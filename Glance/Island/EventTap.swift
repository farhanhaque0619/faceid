import AppKit
import os

/// An active event tap on a thread of its own: it sees chosen events before anything
/// else does and may keep them. The callback has to be quick, because input waits for it.
nonisolated final class EventTap: Sendable {
    enum Verdict { case pass, keep }

    private let receive: @Sendable (CGEventType, CGEvent) -> Verdict
    private let onStall: @Sendable () -> Void
    private struct Parts: @unchecked Sendable {
        var tap: CFMachPort
        var loop: CFRunLoop?
    }
    private let parts = OSAllocatedUnfairLock<Parts?>(initialState: nil)

    /// `nil` without the Accessibility permission. macOS switches off a tap that is too
    /// slow, and `onStall` says so.
    init?(name: String, types: [Int], receive: @escaping @Sendable (CGEventType, CGEvent) -> Verdict, onStall: @escaping @Sendable () -> Void) {
        self.receive = receive
        self.onStall = onStall
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1 }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return Unmanaged<EventTap>.fromOpaque(context).takeUnretainedValue().handle(type, event) == .keep ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return nil }
        let made = Parts(tap: tap)
        parts.withLock { $0 = made }
        // The thread keeps this object alive until its run loop ends.
        Thread.detachNewThread { [self] in
            let isWanted = parts.withLock { parts in
                parts?.loop = CFRunLoopGetCurrent()
                return parts != nil
            }
            guard isWanted else { return }
            Thread.current.name = "Glance \(name)"
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, made.tap, 0), .commonModes)
            CFRunLoopRun()
            withExtendedLifetime(self) {}
        }
    }

    func stop() {
        let old = parts.withLock { parts in
            defer { parts = nil }
            return parts
        }
        guard let old else { return }
        CGEvent.tapEnable(tap: old.tap, enable: false)
        CFMachPortInvalidate(old.tap)
        if let loop = old.loop { CFRunLoopStop(loop) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Verdict {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            onStall()
            return .pass
        }
        return receive(type, event)
    }
}
