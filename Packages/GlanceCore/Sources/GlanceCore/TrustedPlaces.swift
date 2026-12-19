import CoreLocation
import Foundation

/// A named place: a location, some Wi-Fi networks, or both. Any match counts.
public struct TrustedPlace: Codable, Sendable, Identifiable, Equatable {
    public struct Area: Codable, Sendable, Equatable {
        public var latitude: Double
        public var longitude: Double
        public var radius: Double

        public init(latitude: Double, longitude: Double, radius: Double) {
            self.latitude = latitude
            self.longitude = longitude
            self.radius = radius
        }
    }

    public let id: UUID
    public var name: String
    public var area: Area?
    public var networks: [String]

    public init(id: UUID = UUID(), name: String, area: Area? = nil, networks: [String] = []) {
        self.id = id
        self.name = name
        self.area = area
        self.networks = networks
    }
}

public enum PlaceVerdict: Sendable, Equatable {
    /// The feature is off.
    case notRequired
    case trusted(String)
    case untrusted
    /// The network name or location that could settle it isn't known yet, for example right after waking.
    case unknown
    case noPermission

    /// Only a positive answer opens the gate. "Don't know" keeps it shut.
    public var allowsUnlock: Bool {
        switch self {
        case .notRequired, .trusted: true
        case .untrusted, .unknown, .noPermission: false
        }
    }
}

public struct PlaceReading: Sendable {
    public var ssid: String?
    public var latitude: Double
    public var longitude: Double
    public var accuracy: Double?
    public var age: TimeInterval

    public init(ssid: String?, latitude: Double = 0, longitude: Double = 0, accuracy: Double? = nil, age: TimeInterval = 0) {
        self.ssid = ssid
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.age = age
    }
}

public enum PlaceRules {
    static let maximumFixAge: TimeInterval = 600

    public static func evaluate(enabled: Bool, hasPermission: Bool, places: [TrustedPlace], reading: PlaceReading) -> PlaceVerdict {
        guard enabled else { return .notRequired }
        guard hasPermission else { return .noPermission }
        if let ssid = reading.ssid, let place = places.first(where: { $0.networks.contains(ssid) }) {
            return .trusted(place.name)
        }
        let hasFix = reading.accuracy.map { $0 > 0 } == true && reading.age >= 0 && reading.age <= maximumFixAge
        if hasFix, let accuracy = reading.accuracy {
            let here = CLLocation(latitude: reading.latitude, longitude: reading.longitude)
            for place in places {
                guard let area = place.area else { continue }
                let distance = here.distance(from: CLLocation(latitude: area.latitude, longitude: area.longitude))
                // A fix vaguer than the area itself can't show that we're inside it.
                if distance <= area.radius, accuracy <= max(area.radius, 100) { return .trusted(place.name) }
            }
        }
        let mayStillMatch = !hasFix && places.contains { $0.area != nil } || reading.ssid == nil && places.contains { !$0.networks.isEmpty }
        return mayStillMatch ? .unknown : .untrusted
    }
}
