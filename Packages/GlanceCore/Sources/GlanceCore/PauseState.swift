import Foundation

public enum PauseState: Codable, Sendable, Equatable {
    case active
    case pausedIndefinitely
    case pausedUntil(Date)
    case pausedUntilNextUnlock

    public func isPaused(at now: Date) -> Bool {
        switch self {
        case .active: false
        case .pausedIndefinitely, .pausedUntilNextUnlock: true
        case .pausedUntil(let date): now < date
        }
    }

    /// The state after the user unlocks the Mac by hand.
    public func afterManualUnlock() -> PauseState { self == .pausedUntilNextUnlock ? .active : self }
}
