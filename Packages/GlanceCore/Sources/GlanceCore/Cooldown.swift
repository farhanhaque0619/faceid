import Foundation

/// Stops repeated failed scans. Only the app's own feature is paused; Touch ID
/// and the password field are never affected.
public struct FailureCooldown: Sendable, Equatable {
    public var maxFailures: Int
    public var duration: TimeInterval
    public private(set) var failures = 0
    public private(set) var until: TimeInterval?

    public init(maxFailures: Int, duration: TimeInterval) {
        self.maxFailures = max(1, maxFailures)
        self.duration = max(0, duration)
    }

    /// Returns true when this failure starts a cooldown.
    @discardableResult
    public mutating func recordFailure(at now: TimeInterval) -> Bool {
        guard !isActive(at: now) else { return false }
        failures += 1
        guard failures >= maxFailures else { return false }
        until = now + duration
        failures = 0
        return true
    }

    /// Any real unlock proves the owner is here.
    public mutating func reset() {
        failures = 0
        until = nil
    }

    public mutating func isActive(at now: TimeInterval) -> Bool {
        guard let until else { return false }
        if now >= until {
            self.until = nil
            return false
        }
        return true
    }
}
