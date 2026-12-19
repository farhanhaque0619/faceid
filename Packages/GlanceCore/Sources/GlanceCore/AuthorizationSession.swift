import Foundation

/// Seconds on a clock that keeps running during sleep and that changing the
/// system date can't move. Session expiry and cooldowns use this, never `Date`.
public enum MonotonicClock {
    public static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}

/// Whether Glance may currently use the stored password. Starts locked, opens
/// only after Touch ID or the Mac password, and closes itself when idle.
public struct AuthorizationSession: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case locked
        case authorized(lastActivity: TimeInterval)
    }

    public private(set) var state: State = .locked
    /// `nil` means never auto-lock.
    public var idleLimit: TimeInterval?

    public init(idleLimit: TimeInterval?) { self.idleLimit = idleLimit }

    public mutating func authorize(at now: TimeInterval) { state = .authorized(lastActivity: now) }

    public mutating func lock() { state = .locked }

    /// A successful unlock keeps the session alive. It can never open a closed one.
    public mutating func recordActivity(at now: TimeInterval) {
        guard isAuthorized(at: now) else { return }
        state = .authorized(lastActivity: now)
    }

    /// Checks expiry at the moment of use, so a late or missed timer can't extend a session.
    public mutating func isAuthorized(at now: TimeInterval) -> Bool {
        guard case .authorized(let last) = state else { return false }
        // `now < last` should be impossible on a monotonic clock; treat it as expired.
        if now < last || idleLimit.map({ now - last >= $0 }) == true {
            state = .locked
            return false
        }
        return true
    }

    /// When a one-shot timer should fire to drop the key from memory.
    public var expiresAt: TimeInterval? {
        guard case .authorized(let last) = state, let idleLimit else { return nil }
        return last + idleLimit
    }
}
