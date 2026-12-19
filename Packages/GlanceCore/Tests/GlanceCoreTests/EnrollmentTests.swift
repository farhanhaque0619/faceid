import Foundation
import Testing
@testable import GlanceCore

@Suite struct EnrollmentTests {
    private let person = Make.embedding(42)

    private func frame(_ t: TimeInterval, yaw: Float = 0, pitch: Float = 0) -> EnrollmentFrame {
        EnrollmentFrame(time: t, faceCount: 1, faceWidth: 0.3, yaw: yaw, pitch: pitch, sharpness: 200, brightness: 0.5, quality: 0.6)
    }

    private func rejection(_ change: (inout EnrollmentFrame) -> Void) -> EnrollmentHint {
        var collector = EnrollmentCollector(), f = frame(0)
        change(&f)
        #expect(collector.evaluate(f) == nil)
        return collector.hint
    }

    @Test func badFramesExplainThemselves() {
        #expect(rejection { $0.faceCount = 0 } == .noFace)
        #expect(rejection { $0.faceCount = 2 } == .multipleFaces)
        #expect(rejection { $0.faceWidth = 0.05 } == .moveCloser)
        #expect(rejection { $0.faceWidth = 0.9 } == .moveBack)
        #expect(rejection { $0.brightness = 0.05 } == .tooDark)
        #expect(rejection { $0.brightness = 0.97 } == .tooBright)
        #expect(rejection { $0.sharpness = 2 } == .holdStill)
        #expect(rejection { $0.yaw = 0.6 } == .lookStraight)
    }

    /// Drives the collector the way a person would, following its prompts.
    private func enroll(_ collector: inout EnrollmentCollector, neutralPitch: Float = 0) {
        var t = 0.0
        while let target = collector.nextPose, t < 600 {
            t += 1
            let d = target.direction ?? [0, 0]
            let yaw = -d.x * 0.4
            let pitch = neutralPitch - d.y * 0.3
            for _ in 0..<EnrollmentCollector.samplesPerPose {
                t += 0.2
                var f = frame(t, yaw: yaw, pitch: pitch)
                guard let pose = collector.evaluate(f) else { continue }
                f.embedding = Make.embedding(near: person, cosine: 0.9, seed: UInt64(t * 10))
                collector.commit(f, pose: pose)
            }
        }
    }

    @Test(arguments: [0, 0.15, -0.12] as [Float])
    func followingThePromptsFillsAllNinePoses(_ neutralPitch: Float) {
        var collector = EnrollmentCollector()
        enroll(&collector, neutralPitch: neutralPitch)
        #expect(collector.isComplete)
        #expect(collector.progress == 1)
        #expect(Set(collector.samples.map(\.pose)) == Set(EnrollmentPose.allCases))
        #expect(collector.evaluate(frame(999)) == nil)
        #expect(collector.hint == .complete)
    }

    @Test func leftAndRightFollowTheUsersView() {
        var collector = EnrollmentCollector()
        for i in 0..<3 {
            var f = frame(Double(i) * 0.2)
            f.embedding = person
            #expect(collector.evaluate(f) == .center)
            collector.commit(f, pose: .center)
        }
        #expect(collector.evaluate(frame(2, yaw: 0.4)) == .left, "Vision's positive yaw is a turn to the user's left")
        #expect(collector.evaluate(frame(4, yaw: -0.4)) == .right)
        #expect(collector.evaluate(frame(6, pitch: 0.3)) == .down, "Vision's positive pitch is looking down")
        #expect(collector.evaluate(frame(8, pitch: -0.3)) == .up)
        #expect(collector.evaluate(frame(10, yaw: -0.3, pitch: -0.2)) == .upRight)
        #expect(collector.evaluate(frame(12, pitch: -0.1)) == nil)
        #expect(collector.hint == .turnFurther(.up))
        #expect(collector.evaluate(frame(14, yaw: 1.2)) == nil)
        #expect(collector.hint == .tooFar)
    }

    @Test func fastMovementIsRejected() {
        var collector = EnrollmentCollector()
        _ = collector.evaluate(frame(0, yaw: -0.2))
        #expect(collector.evaluate(frame(0.05, yaw: 0.2)) == nil)
        #expect(collector.hint == .holdStill)
    }

    @Test func anotherPersonCannotFinishTheEnrollment() {
        var collector = EnrollmentCollector()
        for i in 0..<3 {
            var f = frame(Double(i) * 0.2)
            f.embedding = person
            collector.commit(f, pose: .center)
        }
        var f = frame(2, yaw: 0.4)
        f.embedding = Make.embedding(777)
        #expect(collector.commit(f, pose: .left) == false)
        #expect(collector.hint == .differentPerson)
    }
}
