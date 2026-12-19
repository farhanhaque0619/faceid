import Foundation

public enum UnlockOutcome: String, Codable, Sendable, CaseIterable {
    case unlocked, notRecognized, spoofSuspected, livenessUnconfirmed, noFace
    case blocked, typingStopped, passwordRejected, cooldownStarted, cameraUnavailable

    public var title: String {
        switch self {
        case .unlocked: "Unlocked"
        case .notRecognized: "Face not recognized"
        case .spoofSuspected: "Looked like a photo or screen"
        case .livenessUnconfirmed: "Couldn't confirm a live face"
        case .noFace: "No face seen"
        case .blocked: "Blocked by a safety check"
        case .typingStopped: "Stopped before finishing"
        case .passwordRejected: "Stored password didn't work"
        case .cooldownStarted: "Cooldown started"
        case .cameraUnavailable: "Camera unavailable"
        }
    }

    public var isFailure: Bool { self != .unlocked && self != .noFace }
}

/// Timestamps and outcomes. No images, embeddings, scores or names.
public struct HistoryEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let date: Date
    public let outcome: UnlockOutcome

    public init(id: UUID = UUID(), date: Date = Date(), outcome: UnlockOutcome) {
        self.id = id
        self.date = date
        self.outcome = outcome
    }
}

public struct UnlockHistory: Codable, Sendable, Equatable {
    public static let limit = 300
    public private(set) var entries: [HistoryEntry] = []

    public init() {}

    public mutating func record(_ outcome: UnlockOutcome, at date: Date = Date()) {
        entries.insert(HistoryEntry(date: date, outcome: outcome), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    public mutating func clear() { entries.removeAll() }
}
