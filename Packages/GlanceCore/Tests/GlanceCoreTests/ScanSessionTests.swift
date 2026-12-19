import CoreGraphics
import Foundation
import Testing
@testable import GlanceCore

@Suite struct ScanSessionTests {
    private let sam = UUID(), alex = UUID()

    private func session(_ strictness: LivenessStrictness = .light) -> ScanSession {
        ScanSession(configuration: ScanConfiguration(threshold: 0.63, strictness: strictness))
    }

    private func frame(
        _ t: TimeInterval, score: Float? = 0.8, id: UUID? = nil, face: CGRect? = Make.face,
        open: CGFloat = 0.4, device: DeviceSample? = nil
    ) -> FrameObservation {
        FrameObservation(
            time: t, face: face, score: face == nil ? nil : score.map { Make.score($0, id: id ?? sam) },
            liveness: face == nil ? nil : LivenessFrame(time: t, pitch: 0, leftEyeOpenness: open, rightEyeOpenness: open, device: device)
        )
    }

    @Test func oneMatchingFrameNeverUnlocks() {
        var s = session(.off)
        #expect(s.observe(frame(0)) == .searching(.awaitingLiveness) || s.verdict == .searching(.comparing))
        _ = s.observe(frame(0.06, score: 0.1))
        _ = s.observe(frame(0.12))
        _ = s.observe(frame(0.18, score: 0.1))
        if case .accepted = s.verdict { Issue.record("accepted without a sustained match") }
    }

    @Test func sustainedMatchUnlocksQuickly() {
        var s = session(.light)
        var accepted: TimeInterval?
        for i in 0..<15 where accepted == nil {
            if case .accepted(let a) = s.observe(frame(Double(i) / 15)) { accepted = a.time }
        }
        #expect((accepted ?? 99) < 0.5)
    }

    @Test func heavyWaitsForABlink() {
        var s = session(.heavy)
        for i in 0..<20 { _ = s.observe(frame(Double(i) / 15)) }
        #expect(s.verdict == .searching(.awaitingLiveness))
        _ = s.observe(frame(20 / 15, open: 0.15))
        _ = s.observe(frame(21 / 15))
        guard case .accepted(let a) = s.verdict else { Issue.record("blink did not confirm"); return }
        #expect(a.confirmedBy == .blink)
        #expect(a.identityID == sam)
    }

    /// The swap attack: an intruder blinks at the camera, then raises the owner's photo.
    @Test func someoneElsesBlinkDoesNotVouchForAPhoto() {
        var s = session(.heavy)
        for i in 0..<12 { _ = s.observe(frame(Double(i) / 15, score: 0.1, open: i == 6 ? 0.15 : 0.4)) }
        for i in 12..<40 { _ = s.observe(frame(Double(i) / 15)) }
        #expect(s.verdict == .searching(.awaitingLiveness))
    }

    @Test func jumpToAnotherFaceDropsProofOfLife() {
        var s = session(.heavy)
        for i in 0..<6 { _ = s.observe(frame(Double(i) / 15)) }
        _ = s.observe(frame(6 / 15, open: 0.15))
        // Before the eyes reopen, the face jumps across the frame.
        let elsewhere = CGRect(x: 0.02, y: 0.3, width: 0.3, height: 0.4)
        for i in 7..<20 { _ = s.observe(frame(Double(i) / 15, face: elsewhere)) }
        #expect(s.verdict == .searching(.awaitingLiveness))
    }

    @Test func switchingBetweenEnrolledPeopleRestartsTheStreak() {
        var s = session(.off)
        for i in 0..<8 { _ = s.observe(frame(Double(i) / 15, id: i.isMultiple(of: 2) ? sam : alex)) }
        if case .accepted = s.verdict { Issue.record("alternating identities must not add up to a match") }
    }

    @Test func spoofBeatsAPerfectMatch() {
        var s = session(.light)
        for i in 0..<6 { _ = s.observe(frame(Double(i) / 15, score: 0.99, device: DeviceSample(faceCoverage: 1, relativeArea: 3))) }
        #expect(s.verdict == .rejected(.spoofSuspected(.device)))
    }

    @Test func strangerIsRejectedAfterTheGracePeriod() {
        var s = session()
        for i in 0..<20 { _ = s.observe(frame(Double(i) / 15, score: 0.1)) }
        #expect(s.verdict == .searching(.comparing))
        for i in 20..<40 { _ = s.observe(frame(Double(i) / 15, score: 0.1)) }
        #expect(s.verdict == .rejected(.notRecognized))
    }

    @Test func verdictsAreFinal() {
        var s = session()
        for i in 0..<40 { _ = s.observe(frame(Double(i) / 15, score: 0.1)) }
        for i in 40..<60 { _ = s.observe(frame(Double(i) / 15, score: 0.99)) }
        #expect(s.verdict == .rejected(.notRecognized))
    }

    @Test func timeoutExplainsItself() {
        var empty = session()
        _ = empty.observe(frame(0, face: nil))
        #expect(empty.timeOut() == .rejected(.noFace))
        #expect(!ScanRejection.noFace.countsAsFailure)

        var still = session(.heavy)
        for i in 0..<10 { _ = still.observe(frame(Double(i) / 15)) }
        #expect(still.timeOut() == .rejected(.livenessUnconfirmed))
        #expect(ScanRejection.livenessUnconfirmed.countsAsFailure)
    }
}
