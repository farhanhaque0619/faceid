import Foundation

/// Every condition for typing the password, in the order they are checked.
public enum UnlockGate: String, CaseIterable, Sendable {
    case sessionAuthorized
    case atLockScreen
    case identityMatched
    case livenessAccepted
    case accessibilityGranted
    case trustedPlace
    // Safety gates beyond the original six.
    case notPaused
    case notCoolingDown
    case passwordTrusted
    case noManualTyping
    case attemptAvailable

    public var blockedMessage: String {
        switch self {
        case .sessionAuthorized: "Session locked. Authorize with Touch ID to resume face unlock."
        case .atLockScreen: "The Mac isn't at the lock screen."
        case .identityMatched: "No enrolled face matched."
        case .livenessAccepted: "Couldn't confirm a live face."
        case .accessibilityGranted: "Accessibility permission is missing."
        case .trustedPlace: "Not at a trusted place."
        case .notPaused: "Face unlock is paused."
        case .notCoolingDown: "Too many failed scans. Use Touch ID or your password."
        case .passwordTrusted: "The stored password needs to be entered again."
        case .noManualTyping: "You started typing, so Glance stepped aside."
        case .attemptAvailable: "Glance already tried once on this lock screen."
        }
    }
}

/// A snapshot of the world, gathered immediately before typing.
public struct UnlockEvidence: Sendable {
    public var now: TimeInterval
    public var sessionAuthorized: Bool
    /// From the window server's session record, never from a notification alone:
    /// any process can post `com.apple.screenIsLocked`.
    public var screenIsLocked: Bool
    /// False while another user's session is in front (fast user switching).
    public var sessionOnConsole: Bool
    public var acceptance: ScanAcceptance?
    public var strictness: LivenessStrictness
    public var accessibilityGranted: Bool
    public var place: PlaceVerdict
    public var isPaused: Bool
    public var isCoolingDown: Bool
    public var passwordTrusted: Bool
    public var userIsTyping: Bool

    public init(
        now: TimeInterval, sessionAuthorized: Bool, screenIsLocked: Bool, sessionOnConsole: Bool,
        acceptance: ScanAcceptance?, strictness: LivenessStrictness, accessibilityGranted: Bool,
        place: PlaceVerdict, isPaused: Bool, isCoolingDown: Bool, passwordTrusted: Bool, userIsTyping: Bool
    ) {
        self.now = now
        self.sessionAuthorized = sessionAuthorized
        self.screenIsLocked = screenIsLocked
        self.sessionOnConsole = sessionOnConsole
        self.acceptance = acceptance
        self.strictness = strictness
        self.accessibilityGranted = accessibilityGranted
        self.place = place
        self.isPaused = isPaused
        self.isCoolingDown = isCoolingDown
        self.passwordTrusted = passwordTrusted
        self.userIsTyping = userIsTyping
    }
}

/// One appearance of the lock screen, from lock to unlock. It owns the single
/// typing attempt, so sleeping, waking, hovering or re-scanning can't earn another.
public struct LockAppearance: Sendable {
    public let id = UUID()
    public private(set) var attemptUsed = false

    public init() {}

    fileprivate mutating func claimAttempt() -> Bool {
        guard !attemptUsed else { return false }
        attemptUsed = true
        return true
    }
}

public struct GateFailure: Error, Sendable, Equatable {
    public let gate: UnlockGate
}

/// Proof that every gate passed. It can't be copied, and nothing outside this
/// file can create one, so "type the password" is unreachable without a full
/// gate check, and each check is good for exactly one attempt.
public struct UnlockPermit: ~Copyable, Sendable {
    public let issuedAt: TimeInterval
    public let identityID: UUID
    /// Stale permits are refused: the world may have moved on.
    public static let lifetime: TimeInterval = 1

    fileprivate init(issuedAt: TimeInterval, identityID: UUID) {
        self.issuedAt = issuedAt
        self.identityID = identityID
    }

    public func isValid(at now: TimeInterval) -> Bool { now >= issuedAt && now - issuedAt <= Self.lifetime }
}

public enum UnlockGatekeeper {
    /// A match older than this no longer says who is in front of the camera.
    static let acceptanceLifetime: TimeInterval = 1

    /// First gate that blocks, or `nil` when all conditions hold.
    public static func firstBlocked(_ e: UnlockEvidence, appearance: LockAppearance) -> UnlockGate? {
        UnlockGate.allCases.first { !passes($0, e, appearance) }
    }

    public static func issuePermit(
        _ evidence: UnlockEvidence, appearance: inout LockAppearance
    ) throws(GateFailure) -> UnlockPermit {
        if let gate = firstBlocked(evidence, appearance: appearance) { throw GateFailure(gate: gate) }
        guard let acceptance = evidence.acceptance else { throw GateFailure(gate: .identityMatched) }
        // Claimed last, so a blocked check never burns the attempt, and claimed
        // before typing, so a crash or abort mid-typing still counts as used.
        guard appearance.claimAttempt() else { throw GateFailure(gate: .attemptAvailable) }
        return UnlockPermit(issuedAt: evidence.now, identityID: acceptance.identityID)
    }

    private static func passes(_ gate: UnlockGate, _ e: UnlockEvidence, _ appearance: LockAppearance) -> Bool {
        switch gate {
        case .sessionAuthorized: return e.sessionAuthorized
        case .atLockScreen: return e.screenIsLocked && e.sessionOnConsole
        case .identityMatched:
            guard let acceptance = e.acceptance else { return false }
            let age = e.now - acceptance.time
            return age >= 0 && age <= acceptanceLifetime
        case .livenessAccepted:
            // Heavy must name the cue that proved life; "nothing objected" isn't enough.
            return e.strictness != .heavy || e.acceptance?.confirmedBy?.role == .confirm
        case .accessibilityGranted: return e.accessibilityGranted
        case .trustedPlace: return e.place.allowsUnlock
        case .notPaused: return !e.isPaused
        case .notCoolingDown: return !e.isCoolingDown
        case .passwordTrusted: return e.passwordTrusted
        case .noManualTyping: return !e.userIsTyping
        case .attemptAvailable: return !appearance.attemptUsed
        }
    }
}

/// Notices the user typing their own password, so Glance never types over them.
/// It sees only how long ago *a* key went down, never which key.
public struct ManualTypingDetector: Sendable {
    private let startedAt: TimeInterval
    private static let slack: TimeInterval = 0.15

    /// Presses before `startedAt` (the Space or wake key that began the scan) are ignored.
    public init(startedAt: TimeInterval) { self.startedAt = startedAt }

    public func isTyping(secondsSinceLastKeyDown age: TimeInterval, now: TimeInterval) -> Bool {
        guard age.isFinite, age >= 0 else { return false }
        return now - age > startedAt + Self.slack
    }
}
