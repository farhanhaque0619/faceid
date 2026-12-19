import Foundation
import Testing
@testable import GlanceCore

@Suite struct PreferencesTests {
    @Test func roundTrips() throws {
        var p = Preferences()
        p.threshold = 0.7
        p.triggers = [.lock]
        p.pause = .pausedUntilNextUnlock
        p.places = [TrustedPlace(name: "Dorm", networks: ["x"])]
        p.notchSize = .alcove
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(p)) == p)
    }

    @Test func safeDefaults() {
        let p = Preferences()
        #expect(p.strictness == .heavy)
        #expect(!p.triggers.contains(.lock))
        #expect(!p.checkForUpdates)
        #expect(p.idleLimit == 43200)
        #expect(!p.acceptedDisclaimer)
    }

    @Test func damagedFieldsFallBackAloneAndNumbersAreClamped() throws {
        let json = #"{"threshold": 0.01, "strictness": "banana", "scanTimeout": 9999, "maxFailures": 0, "haptics": false, "idleLockMinutes": -4}"#
        let p = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(p.threshold == FaceMatcher.thresholdRange.lowerBound)
        #expect(p.strictness == .heavy)
        #expect(p.scanTimeout == 20)
        #expect(p.maxFailures == 2)
        #expect(p.haptics == false)
        #expect(p.idleLimit == nil)
        #expect(p.notchSize == .standard, "settings saved before this choice existed")
    }
}
