import Foundation
import Testing
@testable import GlanceCore

@Suite struct AuthorizationSessionTests {
    @Test func startsLocked() {
        var s = AuthorizationSession(idleLimit: 60)
        #expect(s.isAuthorized(at: 0) == false)
        #expect(s.expiresAt == nil)
    }

    @Test func expiresExactlyAtTheLimit() {
        var s = AuthorizationSession(idleLimit: 60)
        s.authorize(at: 10)
        #expect(s.expiresAt == 70)
        #expect(s.isAuthorized(at: 69.9) == true)
        #expect(s.isAuthorized(at: 70) == false)
        #expect(s.state == .locked)
    }

    @Test func activityExtendsButCannotRevive() {
        var s = AuthorizationSession(idleLimit: 60)
        s.authorize(at: 0)
        s.recordActivity(at: 50)
        #expect(s.isAuthorized(at: 100) == true)
        s.recordActivity(at: 500)
        #expect(s.isAuthorized(at: 500) == false)
        s.lock()
        s.recordActivity(at: 501)
        #expect(s.isAuthorized(at: 501) == false)
    }

    @Test func neverMeansNever() {
        var s = AuthorizationSession(idleLimit: nil)
        s.authorize(at: 0)
        #expect(s.isAuthorized(at: 1e9) == true)
        #expect(s.expiresAt == nil)
    }

    @Test func lockingIsImmediate() {
        var s = AuthorizationSession(idleLimit: nil)
        s.authorize(at: 0)
        s.lock()
        #expect(s.isAuthorized(at: 0) == false)
    }

    @Test func clockGoingBackwardsFailsClosed() {
        var s = AuthorizationSession(idleLimit: 60)
        s.authorize(at: 100)
        #expect(s.isAuthorized(at: 50) == false)
    }

    @Test func shorteningTheLimitAppliesAtOnce() {
        var s = AuthorizationSession(idleLimit: 1000)
        s.authorize(at: 0)
        s.idleLimit = 10
        #expect(s.isAuthorized(at: 20) == false)
    }
}

@Suite struct CooldownTests {
    @Test func startsAfterTheConfiguredFailures() {
        var c = FailureCooldown(maxFailures: 3, duration: 60)
        #expect(c.recordFailure(at: 0) == false)
        #expect(c.recordFailure(at: 1) == false)
        #expect(c.isActive(at: 1) == false)
        #expect(c.recordFailure(at: 2) == true)
        #expect(c.isActive(at: 61.9) == true)
        #expect(c.isActive(at: 62) == false)
    }

    @Test func failuresDuringCooldownDoNotExtendIt() {
        var c = FailureCooldown(maxFailures: 1, duration: 60)
        c.recordFailure(at: 0)
        c.recordFailure(at: 30)
        #expect(c.isActive(at: 60) == false)
    }

    @Test func countRestartsAfterCooldownAndReset() {
        var c = FailureCooldown(maxFailures: 2, duration: 10)
        c.recordFailure(at: 0)
        c.reset()
        #expect(c.recordFailure(at: 1) == false)
        #expect(c.recordFailure(at: 2) == true)
        #expect(c.isActive(at: 20) == false)
        #expect(c.recordFailure(at: 21) == false)
    }

    @Test func sillySettingsAreClamped() {
        #expect(FailureCooldown(maxFailures: 0, duration: -5).maxFailures == 1)
    }
}

@Suite struct PauseTests {
    @Test func pauses() {
        let now = Date(timeIntervalSince1970: 1000)
        #expect(!PauseState.active.isPaused(at: now))
        #expect(PauseState.pausedIndefinitely.isPaused(at: now))
        #expect(PauseState.pausedUntil(now + 5).isPaused(at: now))
        #expect(!PauseState.pausedUntil(now).isPaused(at: now))
    }

    @Test func manualUnlockOnlyEndsItsOwnPause() {
        #expect(PauseState.pausedUntilNextUnlock.afterManualUnlock() == .active)
        #expect(PauseState.pausedIndefinitely.afterManualUnlock() == .pausedIndefinitely)
    }
}

@Suite struct UnlockGateTests {
    /// Each entry breaks exactly one condition and names the gate that must stop it.
    static let breaks: [(UnlockGate, @Sendable (inout UnlockEvidence) -> Void)] = [
        (.sessionAuthorized, { $0.sessionAuthorized = false }),
        (.atLockScreen, { $0.screenIsLocked = false }),
        (.atLockScreen, { $0.sessionOnConsole = false }),
        (.identityMatched, { $0.acceptance = nil }),
        (.identityMatched, { $0.acceptance = Make.acceptance(time: $0.now - 5) }),
        (.identityMatched, { $0.acceptance = Make.acceptance(time: $0.now + 5) }),
        (.livenessAccepted, { $0.acceptance = Make.acceptance(time: $0.now, cue: nil) }),
        (.livenessAccepted, { $0.acceptance = Make.acceptance(time: $0.now, cue: .glare) }),
        (.accessibilityGranted, { $0.accessibilityGranted = false }),
        (.trustedPlace, { $0.place = .untrusted }),
        (.trustedPlace, { $0.place = .unknown }),
        (.trustedPlace, { $0.place = .noPermission }),
        (.notPaused, { $0.isPaused = true }),
        (.notCoolingDown, { $0.isCoolingDown = true }),
        (.passwordTrusted, { $0.passwordTrusted = false }),
        (.noManualTyping, { $0.userIsTyping = true }),
    ]

    @Test func allGatesPassingIssuesAPermit() throws {
        var appearance = LockAppearance()
        let permit = try UnlockGatekeeper.issuePermit(Make.evidence(), appearance: &appearance)
        let validity = [100.5, 102, 99].map { permit.isValid(at: $0) }
        #expect(validity == [true, false, false], "good for one second, and never before it was issued")
    }

    @Test(arguments: breaks.indices)
    func eachGateIndependentlyBlocksTyping(_ index: Int) {
        let (gate, breakIt) = Self.breaks[index]
        var evidence = Make.evidence(), appearance = LockAppearance()
        breakIt(&evidence)
        #expect(throws: GateFailure(gate: gate)) { _ = try UnlockGatekeeper.issuePermit(evidence, appearance: &appearance).issuedAt }
        #expect(!appearance.attemptUsed, "a blocked check must not burn the attempt")
    }

    @Test func everyGateIsCovered() {
        let covered = Set(Self.breaks.map(\.0)).union([.attemptAvailable])
        #expect(covered == Set(UnlockGate.allCases))
    }

    @Test func onlyOneAttemptPerLockScreen() throws {
        var appearance = LockAppearance()
        _ = try UnlockGatekeeper.issuePermit(Make.evidence(), appearance: &appearance).issuedAt
        #expect(throws: GateFailure(gate: .attemptAvailable)) {
            _ = try UnlockGatekeeper.issuePermit(Make.evidence(now: 500), appearance: &appearance).issuedAt
        }
        var next = LockAppearance()
        _ = try UnlockGatekeeper.issuePermit(Make.evidence(), appearance: &next).issuedAt
    }

    @Test func gatesAreCheckedInOrder() {
        var evidence = Make.evidence()
        evidence.sessionAuthorized = false
        evidence.screenIsLocked = false
        evidence.isPaused = true
        #expect(UnlockGatekeeper.firstBlocked(evidence, appearance: LockAppearance()) == .sessionAuthorized)
        #expect(Array(UnlockGate.allCases.prefix(6)) == [
            .sessionAuthorized, .atLockScreen, .identityMatched, .livenessAccepted, .accessibilityGranted, .trustedPlace,
        ])
    }

    @Test func lightAndOffDoNotNeedAConfirmCue() {
        for strictness in [LivenessStrictness.light, .off] {
            var evidence = Make.evidence()
            evidence.strictness = strictness
            evidence.acceptance = Make.acceptance(time: evidence.now, cue: nil)
            #expect(UnlockGatekeeper.firstBlocked(evidence, appearance: LockAppearance()) == nil)
        }
    }

    @Test func manualTypingIsNoticed() {
        let detector = ManualTypingDetector(startedAt: 100)
        #expect(!detector.isTyping(secondsSinceLastKeyDown: 2, now: 101), "the key that woke the Mac")
        #expect(detector.isTyping(secondsSinceLastKeyDown: 0.1, now: 101))
        #expect(!detector.isTyping(secondsSinceLastKeyDown: .infinity, now: 101))
    }
}

@Suite struct TrustedPlacesTests {
    private let home = TrustedPlace(name: "Home", area: .init(latitude: 40, longitude: -75, radius: 150), networks: ["HomeNet"])

    private func verdict(enabled: Bool = true, permission: Bool = true, _ reading: PlaceReading, places: [TrustedPlace]? = nil) -> PlaceVerdict {
        PlaceRules.evaluate(enabled: enabled, hasPermission: permission, places: places ?? [home], reading: reading)
    }

    @Test func offNeverBlocks() {
        #expect(verdict(enabled: false, permission: false, PlaceReading(ssid: nil)).allowsUnlock)
    }

    @Test func networksMatchExactly() {
        #expect(verdict(PlaceReading(ssid: "HomeNet")) == .trusted("Home"))
        #expect(!verdict(PlaceReading(ssid: "homenet")).allowsUnlock)
        let networkOnly = [TrustedPlace(name: "Home", networks: ["HomeNet"])]
        #expect(verdict(PlaceReading(ssid: "homenet"), places: networkOnly) == .untrusted)
    }

    @Test func locationNeedsToBeNearFreshAndPrecise() {
        func at(_ lat: Double, accuracy: Double = 30, age: TimeInterval = 5) -> PlaceVerdict {
            verdict(PlaceReading(ssid: "Cafe", latitude: lat, longitude: -75, accuracy: accuracy, age: age))
        }
        #expect(at(40.0005) == .trusted("Home"))
        #expect(at(40.01) == .untrusted)
        #expect(at(40, accuracy: 5000) == .untrusted)
        // No usable location yet, so a fresh one may still settle it. Either way: not now.
        #expect(at(40, age: 3600) == .unknown)
        #expect(at(40, accuracy: -1) == .unknown)
        #expect(!PlaceVerdict.unknown.allowsUnlock)
    }

    @Test func everythingUncertainStaysPaused() {
        #expect(verdict(PlaceReading(ssid: nil)) == .unknown)
        let areaOnly = [TrustedPlace(name: "Work", area: .init(latitude: 40, longitude: -75, radius: 150))]
        #expect(verdict(PlaceReading(ssid: "OfficeNet"), places: areaOnly) == .unknown)
        #expect(verdict(permission: false, PlaceReading(ssid: "HomeNet")) == .noPermission)
        #expect(verdict(PlaceReading(ssid: "HomeNet"), places: []) == .untrusted)
    }
}

@Suite struct MiscTests {
    @Test func historyIsCappedAndNewestFirst() {
        var h = UnlockHistory()
        for i in 0..<(UnlockHistory.limit + 20) { h.record(i.isMultiple(of: 2) ? .unlocked : .noFace, at: Date(timeIntervalSince1970: Double(i))) }
        #expect(h.entries.count == UnlockHistory.limit)
        #expect(h.entries[0].date > h.entries[1].date)
        h.clear()
        #expect(h.entries.isEmpty)
    }

    @Test func versionComparison() {
        #expect(UpdatePolicy.isNewer("1.10", than: "1.9"))
        #expect(UpdatePolicy.isNewer("2", than: "1.9.9"))
        #expect(!UpdatePolicy.isNewer("1.0.0", than: "1.0"))
        #expect(!UpdatePolicy.isNewer("banana", than: "1.0"))
        #expect(!UpdatePolicy.isNewer("", than: "1.0"))
    }

    @Test func edgeLightNeedsSustainedDarknessAndLatches() {
        var d = EdgeLightDecider(startedAt: 0)
        #expect(d.observe(luma: 0, at: 0.1) == false, "auto-exposure is still settling")
        #expect(d.observe(luma: 0.02, at: 0.8) == false)
        #expect(d.observe(luma: 0.5, at: 1.0) == false)
        #expect(d.observe(luma: 0.02, at: 1.2) == false)
        #expect(d.observe(luma: 0.02, at: 1.4) == false)
        #expect(d.observe(luma: 0.02, at: 1.6) == true)
        #expect(d.observe(luma: 0.9, at: 2) == false, "reports turning on only once")
        #expect(d.isOn)
    }
}
