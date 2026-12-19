// Recovering from a camera that "runs" but delivers nothing after a deep sleep,
// and refusing formats too slow to stream, follow the Glance reference
// implementation (https://github.com/jonnyoo/glance, MIT, (c) 2026 Jonathan Zhou).

import AppKit
@preconcurrency import AVFoundation
import GlanceCore
import os

nonisolated enum CameraError: LocalizedError, Sendable {
    case notAllowed, noCamera, stoppedResponding, modelUnavailable, interrupted

    var errorDescription: String? {
        switch self {
        case .notAllowed: "Glance doesn't have permission to use the camera."
        case .noCamera: "No usable camera was found."
        case .stoppedResponding: "The camera stopped responding."
        case .interrupted: "The camera stopped because the Mac locked or a scan needed it."
        case .modelUnavailable: "The face recognition model couldn't be loaded. Reinstall Glance."
        }
    }
}

/// One frame, in memory only. Nothing in this app writes pixels to disk.
nonisolated struct CameraFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let time: TimeInterval
    /// Average brightness of the whole picture, 0...1, for the edge light.
    let luma: Double
}

/// Identifies one use of the camera, so that a window closing late can't switch
/// off a scan that has started since.
nonisolated final class CameraLease: Sendable {
    enum Purpose { case scan, preview }
    let purpose: Purpose
    init(_ purpose: Purpose) { self.purpose = purpose }
}

/// Owns the capture session. It runs only between `start` and `stop`, so the
/// camera light is on exactly while Glance is looking.
///
/// Opening a camera can block for hundreds of milliseconds, so all session work
/// stays on `sessionQueue`. Frames arrive on their own queue, where late frames
/// are dropped: if analysis is slower than the camera, it just sees fewer frames.
nonisolated final class CameraController: NSObject, @unchecked Sendable {
    /// Shared with the preview layer during onboarding.
    let session = AVCaptureSession()

    private struct Run {
        let lease: CameraLease
        let onFrame: @Sendable (CameraFrame) -> Void
        let onFailure: @Sendable (CameraError) -> Void
        var lastFrameAt: TimeInterval?
    }

    private let sessionQueue = DispatchQueue(label: "glance.camera.session", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "glance.camera.frames", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private let run = OSAllocatedUnfairLock<Run?>(initialState: nil)

    // Confined to sessionQueue.
    private var input: AVCaptureDeviceInput?
    private var inputIsStale = false
    private var isConfigured = false
    private var preference = CameraPreference()
    private var restarts = 0
    private var startedAt: TimeInterval = 0
    private var watchdog: DispatchSourceTimer?
    private var tokens: [any NSObjectProtocol] = []

    private static let frameTimeout: TimeInterval = 2.5
    private static let maximumRestarts = 2
    private static let minimumFrameRate = 15.0
    /// Enough to catch a blink in three or four frames, at a third of one core.
    private static let maximumFrameRate = 24.0

    override init() {
        super.init()
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                sessionQueue.async { [weak self] in self?.restart(reason: "runtime error") }
            },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
                let id = (note.object as? AVCaptureDevice)?.uniqueID
                guard let self, let id else { return }
                sessionQueue.async { [weak self] in
                    guard let self, id == input?.device.uniqueID else { return }
                    restart(reason: "camera disconnected")
                }
            },
        ]
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    static var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    /// Frames arrive on a background queue until the lease is stopped. There is one
    /// camera, so a new lease interrupts the previous one.
    func start(
        _ preference: CameraPreference, lease: CameraLease,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onFailure: @escaping @Sendable (CameraError) -> Void
    ) {
        guard Self.isAuthorized else { return onFailure(.notAllowed) }
        // A preview that took a moment to prepare may arrive after the Mac locked.
        if lease.purpose == .preview, LockScreen.state()?.isLocked ?? true || LockScreen.isDisplayAsleep { return onFailure(.interrupted) }
        let previous = run.withLock { state in
            defer { state = Run(lease: lease, onFrame: onFrame, onFailure: onFailure) }
            return state
        }
        previous?.onFailure(.interrupted)
        sessionQueue.async { [self] in
            // A stop may have overtaken this start.
            guard run.withLock({ $0?.lease === lease }) else { return }
            self.preference = preference
            restarts = 0
            open()
        }
    }

    /// Turns the hardware off at once. Does nothing if someone else has the camera by now.
    func stop(_ lease: CameraLease) {
        let wasRunning = run.withLock { state in
            guard state?.lease === lease else { return false }
            state = nil
            return true
        }
        if wasRunning { turnOff() }
    }

    /// Takes the camera away from whoever has it: the Mac locked or is going to sleep.
    func interrupt() {
        let current = run.withLock { state in
            defer { state = nil }
            return state
        }
        guard let current else { return }
        turnOff()
        current.onFailure(.interrupted)
    }

    private func turnOff() {
        sessionQueue.async { [self] in
            guard run.withLock({ $0 == nil }) else { return }
            watchdog?.cancel()
            watchdog = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    /// After sleep a camera input can be dead while claiming to be fine, so the
    /// next start opens a fresh one.
    func inputMayBeStale() {
        sessionQueue.async { [self] in
            inputIsStale = true
            if run.withLock({ $0 != nil }) { restart(reason: "system sleep") }
        }
    }

    // MARK: Session queue

    private func open() {
        configureOnce()
        guard let device = CameraCatalog.resolve(preference) else { return fail(.noCamera) }
        if inputIsStale || input?.device.uniqueID != device.uniqueID || input == nil {
            if session.isRunning { session.stopRunning() }
            guard attach(device) else { return fail(.noCamera) }
        }
        if !session.isRunning { session.startRunning() }
        startedAt = MonotonicClock.now()
        run.withLock { $0?.lastFrameAt = nil }
        startWatchdog()
    }

    private func configureOnce() {
        guard !isConfigured else { return }
        isConfigured = true
        session.beginConfiguration()
        output.alwaysDiscardsLateVideoFrames = true
        // The camera's own format: no per-frame color conversion, and the first
        // plane is already the brightness image.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: frameQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
    }

    private func attach(_ device: AVCaptureDevice) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for old in session.inputs { session.removeInput(old) }
        input = nil
        guard let new = try? AVCaptureDeviceInput(device: device), session.canAddInput(new) else {
            Log.camera.error("Couldn't open the camera")
            return false
        }
        session.addInput(new)
        input = new
        inputIsStale = false
        chooseFormat(for: device)
        return true
    }

    /// 1080p where available: enough face detail for the glare cue, without the
    /// cost of 4K. Formats that can't sustain 15 fps are for stills.
    private func chooseFormat(for device: AVCaptureDevice) {
        func area(_ format: AVCaptureDevice.Format) -> Int {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(size.width) * Int(size.height)
        }
        let best = device.formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return max(size.width, size.height) <= 1920
                && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Self.minimumFrameRate }
        }.max { area($0) < area($1) }
        guard let best, (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        device.activeFormat = best
        if best.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Self.maximumFrameRate && $0.maxFrameRate > Self.maximumFrameRate }) {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(Self.maximumFrameRate))
        }
    }

    /// Frames arriving is the only proof that a camera works. Exists only during a scan.
    private func startWatchdog() {
        watchdog?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, let current = self.run.withLock({ $0 }) else { return }
            if MonotonicClock.now() - (current.lastFrameAt ?? self.startedAt) > Self.frameTimeout { self.restart(reason: "no frames") }
        }
        timer.resume()
        watchdog = timer
    }

    private func restart(reason: String) {
        inputIsStale = true
        guard run.withLock({ $0 != nil }) else { return }
        guard restarts < Self.maximumRestarts else { return fail(.stoppedResponding) }
        restarts += 1
        Log.camera.notice("Restarting camera: \(reason, privacy: .public)")
        if session.isRunning { session.stopRunning() }
        open()
    }

    private func fail(_ error: CameraError) {
        let current = run.withLock { state in
            defer { state = nil }
            return state
        }
        watchdog?.cancel()
        watchdog = nil
        if session.isRunning { session.stopRunning() }
        Log.camera.error("Camera failed: \(error.localizedDescription, privacy: .public)")
        current?.onFailure(error)
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = MonotonicClock.now()
        let handler = run.withLock { state -> (@Sendable (CameraFrame) -> Void)? in
            state?.lastFrameAt = now
            return state?.onFrame
        }
        guard let handler, let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        autoreleasepool { handler(CameraFrame(pixels: pixels, time: now, luma: FrameLuma.average(pixels))) }
    }
}

nonisolated enum FrameLuma {
    /// Reads one pixel in a few hundred straight from the brightness plane.
    static func average(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferIsPlanar(buffer), let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return 0.5 }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var sum = 0, count = 0
        for y in Swift.stride(from: 0, to: height, by: 24) {
            for x in Swift.stride(from: 0, to: width, by: 24) {
                sum += Int(base.load(fromByteOffset: y * stride + x, as: UInt8.self))
                count += 1
            }
        }
        return count > 0 ? Double(sum) / Double(count) / 255 : 0.5
    }
}
