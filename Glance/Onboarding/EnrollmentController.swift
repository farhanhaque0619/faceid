import Foundation
import GlanceCore
import os

/// Runs the guided face capture. Frames stay in memory for the length of one
/// callback; what survives is a list of embeddings.
@Observable
final class EnrollmentController {
    struct Snapshot: Sendable {
        var hint: EnrollmentHint = .noFace
        var counts: [EnrollmentPose: Int] = [:]
        /// Head direction from neutral, in the mirrored view. Length 1 fills a pose.
        var turn: SIMD2<Float>?
        var progress = 0.0
        var samples: [FaceSample] = []
        var isComplete = false
    }

    private(set) var snapshot = Snapshot()
    private(set) var problem: String?
    private(set) var isRunning = false
    @ObservationIgnored var onComplete: (([FaceSample]) -> Void)?
    @ObservationIgnored private let scanner: FaceScanner
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var lease = CameraLease(.preview)

    init(scanner: FaceScanner) { self.scanner = scanner }

    var camera: CameraController { scanner.camera }

    func start(camera preference: CameraPreference) {
        stop()
        snapshot = Snapshot()
        problem = nil
        isRunning = true
        let worker = EnrollmentWorker(), lease = CameraLease(.preview)
        self.lease = lease
        starting = Task { [weak self, scanner] in
            do {
                let pipeline = try await scanner.pipeline()
                guard !Task.isCancelled else { return }
                scanner.camera.start(preference, lease: lease) { frame in
                    guard let snapshot = worker.process(frame, with: pipeline) else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { if self?.lease === lease { self?.receive(snapshot) } } }
                } onFailure: { error in
                    DispatchQueue.main.async { MainActor.assumeIsolated { if self?.lease === lease { self?.fail(error.localizedDescription) } } }
                }
            } catch { self?.fail(error.localizedDescription) }
        }
    }

    func stop() {
        starting?.cancel()
        starting = nil
        guard isRunning else { return }
        isRunning = false
        scanner.camera.stop(lease)
    }

    private func receive(_ next: Snapshot) {
        guard isRunning else { return }
        snapshot = next
        if next.isComplete {
            stop()
            onComplete?(next.samples)
        }
    }

    private func fail(_ message: String) {
        stop()
        problem = message
    }
}

nonisolated private final class EnrollmentWorker: Sendable {
    private let collector = OSAllocatedUnfairLock(initialState: EnrollmentCollector())

    func process(_ frame: CameraFrame, with pipeline: FacePipeline) -> EnrollmentController.Snapshot? {
        guard !collector.withLock({ $0.isComplete }) else { return nil }
        func measurements(_ reading: FaceReading?) -> EnrollmentFrame {
            EnrollmentFrame(
                time: frame.time, faceCount: reading?.face.faceCount ?? 0, faceWidth: Float(reading?.face.normalizedBox.width ?? 0),
                // An unknown angle must not pass for "looking straight ahead".
                yaw: Float(reading?.face.yaw ?? .infinity), pitch: Float(reading?.face.pitch ?? .infinity), sharpness: reading?.sharpness ?? 0,
                brightness: reading?.brightness ?? 0, quality: reading?.face.quality ?? 0, embedding: reading?.embedding
            )
        }
        var pose: EnrollmentPose?, wasEvaluated = false
        let reading = pipeline.enroll(frame.pixels) { reading in
            let cheap = measurements(reading)
            wasEvaluated = true
            pose = collector.withLock { $0.evaluate(cheap) }
            return pose != nil
        }
        let full = measurements(reading)
        let chosen = pose, needsHint = !wasEvaluated, sawFace = reading != nil
        return collector.withLock { collector in
            if let chosen { collector.commit(full, pose: chosen) } else if needsHint { _ = collector.evaluate(full) }
            return EnrollmentController.Snapshot(
                hint: collector.hint, counts: Dictionary(uniqueKeysWithValues: EnrollmentPose.allCases.map { ($0, collector.count(for: $0)) }),
                turn: sawFace && full.yaw.isFinite ? collector.turn(yaw: full.yaw, pitch: full.pitch) : nil, progress: collector.progress,
                samples: collector.isComplete ? collector.samples : [], isComplete: collector.isComplete
            )
        }
    }
}
