import Foundation

public enum ScanTrigger: String, Codable, CaseIterable, Sendable {
    case wake, lock, space

    public var title: String {
        switch self {
        case .wake: "When the Mac wakes"
        case .lock: "When the screen locks"
        case .space: "When I press Space at the lock screen"
        }
    }
}
