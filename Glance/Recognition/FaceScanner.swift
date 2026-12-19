import Foundation
import GlanceCore
import os

/// Runs one scan at a time: camera on, decide, camera off.
///
/// Frames are analyzed and judged entirely on the camera's queue. The main actor
/// hears only about changes, so a scan can't disturb the notch animation.
class FaceScanner {
    enum Event: Sendable {
        case cameraReady
        case progress(ScanProgress)
        case roomIsDark
        case finished(ScanVerdict)
        case cameraFailed(CameraError)
    }

    let camera = CameraController()
    private(set) var isScanning = false
    private var worker: ScanWorker?
    private var lease = CameraLease(.scan)
    private var startup: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var activity: (any NSObjectProtocol)?

    /// Loaded once and kept: the model is small, and loading it at the lock
    /// screen would cost more time than the scan.
    private var modelTask: Task<any FaceEmbedder, any Error>?

    @discardableResult
    func loadModel() async throws -> any FaceEmbedder {
        if let modelTask { return try await modelTask.value }
        let task = Task.detached(priority: .userInitiated) { () -> any FaceEmbedder in try ArcFaceEmbedder() }
        modelTask = task
        do { return try await task.value } catch {
            modelTask = nil
            throw error
        }
    }

    /// A fresh pipeline around the loaded model. Don't keep it after the camera
    /// stops: its Core Image context wakes the process every three seconds for as
    /// long as it exists, even when nothing is drawn.
    func pipeline() async throws -> FacePipeline { FacePipeline(embedder: try await loadModel()) }

    /// `onEvent` gets exactly one `.finished` or `.cameraFailed`, unless the scan is cancelled first.
    func scan(
        identities: [PreparedIdentity], configuration: ScanConfiguration, timeout: TimeInterval,
        camera preference: CameraPreference, onEvent: @escaping @MainActor (Event) -> Void
    ) {
        cancel()
        isScanning = true
        let worker = ScanWorker(identities: identities, configuration: configuration), lease = CameraLease(.scan)
        self.worker = worker
        self.lease = lease
        // Without this, App Nap may slow a background app's queues mid-scan.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Face scan")

        let deliver: @Sendable (Event) -> Void = { [weak self, camera] event in
            let isFinal = switch event {
            case .finished, .cameraFailed: true
            default: false
            }
            // Before anything else, so the camera light goes out with the decision.
            if isFinal { camera.stop(lease) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.worker === worker else { return }
                    if isFinal { self.end() }
                    // The clock starts with the first frame: a slow camera shouldn't eat the user's time.
                    if case .cameraReady = event { self.startClock(timeout, onEvent: onEvent) }
                    onEvent(event)
                }
            }
        }

        // The camera first: it needs a second to power up, and nothing can shorten
        // that. Everything else gets ready in the meantime.
        camera.start(preference, lease: lease) { worker.process($0, deliver: deliver) } onFailure: { deliver(.cameraFailed($0)) }
        startup = Task { [weak self] in
            do {
                guard let embedder = try await self?.loadModel(), !Task.isCancelled else { return }
                await Task.detached(priority: .userInitiated) { worker.prepare(FacePipeline(embedder: embedder)) }.value
            } catch {
                guard !Task.isCancelled else { return }
                Log.app.error("Model failed to load: \(error.localizedDescription, privacy: .public)")
                deliver(.cameraFailed(.modelUnavailable))
            }
        }
    }

    private func startClock(_ timeout: TimeInterval, onEvent: @escaping @MainActor (Event) -> Void) {
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, !Task.isCancelled, let verdict = worker?.timeOut() else { return }
            camera.stop(lease)
            end()
            onEvent(.finished(verdict))
        }
    }

    func cancel() {
        guard isScanning else { return }
        worker?.cancel()
        camera.stop(lease)
        end()
    }

    private func end() {
        isScanning = false
        worker = nil
        startup?.cancel()
        startup = nil
        deadline?.cancel()
        deadline = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

/// One scan's decision state, guarded by a lock because frames and the timeout
/// come from different queues. Whichever settles first wins; the other is ignored.
nonisolated private final class ScanWorker: Sendable {
    private struct State {
        var session: ScanSession
        var light: EdgeLightDecider?
        var lastProgress: ScanProgress?
        var isDone = false
        /// Missing while it warms up. Frames that arrive earlier are skipped.
        var pipeline: FacePipeline?
    }

    private let identities: [PreparedIdentity]
    /// With the checks off there's no point in measuring.
    private let checksLiveness: Bool
    private let state: OSAllocatedUnfairLock<State>

    init(identities: [PreparedIdentity], configuration: ScanConfiguration) {
        self.identities = identities
        checksLiveness = configuration.strictness != .off
        state = OSAllocatedUnfairLock(initialState: State(session: ScanSession(configuration: configuration)))
    }

    func cancel() {
        state.withLock {
            $0.isDone = true
            $0.pipeline = nil
        }
    }

    func prepare(_ pipeline: FacePipeline) {
        pipeline.warmUp(checksLiveness: checksLiveness)
        state.withLock { if !$0.isDone { $0.pipeline = pipeline } }
    }

    func timeOut() -> ScanVerdict? {
        state.withLock { state in
            guard !state.isDone else { return nil }
            state.isDone = true
            return state.session.timeOut()
        }
    }

    func process(_ frame: CameraFrame, deliver: @Sendable (FaceScanner.Event) -> Void) {
        let ready: (pipeline: FacePipeline, event: FaceScanner.Event?)? = state.withLock { state in
            guard !state.isDone, let pipeline = state.pipeline else { return nil }
            guard state.light != nil else {
                state.light = EdgeLightDecider(startedAt: frame.time)
                return (pipeline, .cameraReady)
            }
            return (pipeline, state.light?.observe(luma: frame.luma, at: frame.time) == true ? .roomIsDark : nil)
        }
        guard let (pipeline, opening) = ready else { return }
        if let opening { deliver(opening) }

        let reading = pipeline.scan(frame.pixels, time: frame.time, checksLiveness: checksLiveness, measuresQuality: false)
        let observation = FrameObservation(
            time: frame.time, face: reading?.face.normalizedBox,
            score: reading?.embedding.flatMap { FaceMatcher.best($0, in: identities) }, liveness: reading?.liveness
        )
        let event: FaceScanner.Event? = state.withLock { state in
            // The timeout may have settled this scan during the analysis.
            guard !state.isDone else { return nil }
            let verdict = state.session.observe(observation)
            guard case .searching(let progress) = verdict else {
                state.isDone = true
                return .finished(verdict)
            }
            guard progress != state.lastProgress else { return nil }
            state.lastProgress = progress
            return .progress(progress)
        }
        if let event { deliver(event) }
    }
}
