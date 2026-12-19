import AppKit
import GlanceCore
import os
import SwiftUI

/// Live numbers behind every decision, for tuning. Reached from Settings > About
/// by clicking the icon five times. It can't unlock or type anything, and its
/// sliders affect only this window.
@Observable
final class FaceLabController {
    struct Report: Sendable {
        var imageSize = CGSize.zero
        var box: CGRect?
        var points: [CGPoint] = []
        var faceCount = 0
        var quality: Float = 0, sharpness: Float = 0, brightness: Float = 0
        var yaw: Double?, pitch: Double?
        var eyes: (left: Double?, right: Double?) = (nil, nil)
        var glare: GlareSample?, device: DeviceSample?
        var roomLuma = 0.0
        var score: MatchScore?
        var statuses: [LivenessCue: CueStatus] = [:]
        var verdict = ScanVerdict.searching(.looking)
        var milliseconds = 0.0, framesPerSecond = 0.0
    }

    private(set) var report = Report()
    private(set) var problem: String?
    var threshold = FaceMatcher.defaultThreshold { didSet { restart() } }
    var strictness = LivenessStrictness.heavy { didSet { restart() } }
    var tuning = LivenessTuning.standard { didSet { restart() } }

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var worker: FaceLabWorker?
    @ObservationIgnored private var lease = CameraLease(.preview)

    init(model: AppModel) {
        self.model = model
        threshold = model.settings.values.threshold
        strictness = model.settings.values.strictness
    }

    var scanner: FaceScanner { model.coordinator.scanner }
    var hasIdentities: Bool { !model.identities.prepared.isEmpty }

    func start() {
        let worker = FaceLabWorker(identities: model.identities.prepared, configuration: configuration)
        self.worker = worker
        problem = nil
        let lease = CameraLease(.preview)
        self.lease = lease
        Task { [weak self, scanner] in
            do {
                let pipeline = try await scanner.pipeline()
                guard let self, self.worker === worker else { return }
                let p = model.settings.values
                scanner.camera.start(CameraPreference(primaryID: p.cameraID, externalID: p.externalCameraID), lease: lease) { frame in
                    let report = worker.process(frame, with: pipeline)
                    DispatchQueue.main.async { MainActor.assumeIsolated { if self.worker === worker { self.report = report } } }
                } onFailure: { error in
                    DispatchQueue.main.async { MainActor.assumeIsolated { if self.worker === worker { self.problem = error.localizedDescription } } }
                }
            } catch { self?.problem = error.localizedDescription }
        }
    }

    func stop() {
        guard worker != nil else { return }
        worker = nil
        scanner.camera.stop(lease)
    }

    func restart() { worker?.reset(configuration) }

    private var configuration: ScanConfiguration { ScanConfiguration(threshold: threshold, strictness: strictness, tuning: tuning) }
}

nonisolated private final class FaceLabWorker: Sendable {
    private struct State {
        var session: ScanSession
        /// Keep a final verdict on screen for a moment before starting over.
        var settledAt: TimeInterval?
        var lastFrameAt: TimeInterval?
        var rate = 0.0
    }

    private let identities: [PreparedIdentity]
    private let state: OSAllocatedUnfairLock<State>

    init(identities: [PreparedIdentity], configuration: ScanConfiguration) {
        self.identities = identities
        state = OSAllocatedUnfairLock(initialState: State(session: ScanSession(configuration: configuration)))
    }

    func reset(_ configuration: ScanConfiguration) {
        state.withLock {
            $0.session = ScanSession(configuration: configuration)
            $0.settledAt = nil
        }
    }

    func process(_ frame: CameraFrame, with pipeline: FacePipeline) -> FaceLabController.Report {
        let began = MonotonicClock.now()
        let reading = pipeline.scan(frame.pixels, time: frame.time)
        let spent = MonotonicClock.now() - began
        let score = reading?.embedding.flatMap { FaceMatcher.best($0, in: identities) }

        var report = FaceLabController.Report()
        report.imageSize = CGSize(width: CVPixelBufferGetWidth(frame.pixels), height: CVPixelBufferGetHeight(frame.pixels))
        report.roomLuma = frame.luma
        report.score = score
        report.milliseconds = spent * 1000
        if let reading {
            report.box = reading.face.box
            report.points = Array(reading.face.points.values.joined()) + reading.face.contour
            report.faceCount = reading.face.faceCount
            (report.quality, report.sharpness, report.brightness) = (reading.face.quality, reading.sharpness, reading.brightness)
            (report.yaw, report.pitch) = (reading.face.yaw.map(Double.init), reading.face.pitch.map(Double.init))
            report.eyes = (reading.liveness?.leftEyeOpenness.map(Double.init), reading.liveness?.rightEyeOpenness.map(Double.init))
            (report.glare, report.device) = (reading.liveness?.glare, reading.liveness?.device)
        }
        let partial = report, face = reading?.face.normalizedBox, liveness = reading?.liveness
        return state.withLock { state in
            var report = partial
            if let settledAt = state.settledAt, frame.time - settledAt > 1.5 {
                state.session = ScanSession(configuration: state.session.configuration)
                state.settledAt = nil
            }
            report.verdict = state.session.observe(FrameObservation(
                time: frame.time, face: face, score: score, liveness: liveness
            ))
            if case .searching = report.verdict {} else if state.settledAt == nil { state.settledAt = frame.time }
            report.statuses = state.session.liveness.statuses
            if let last = state.lastFrameAt, frame.time > last { state.rate = state.rate * 0.9 + 0.1 / (frame.time - last) }
            state.lastFrameAt = frame.time
            report.framesPerSecond = state.rate
            return report
        }
    }
}

struct FaceLabView: View {
    @Bindable var lab: FaceLabController

    private var report: FaceLabController.Report { lab.report }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                CameraPreview(session: lab.scanner.camera.session)
                    .background(.black)
                    .overlay { LandmarkOverlay(report: report) }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 10))
                HStack {
                    Text(verdict).font(.title3.weight(.semibold)).foregroundStyle(verdictColor)
                    Spacer()
                    Button("Start Over") { lab.restart() }
                }
                if let problem = lab.problem {
                    HStack {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Button("Try Again") { lab.start() }
                    }
                }
                if !lab.hasIdentities { Label("No faces loaded. Authorize the session to see match scores.", systemImage: "lock").foregroundStyle(.secondary) }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    row("Best match", report.score.map { "\($0.name)  \(number(Double($0.value)))" })
                    row("To average / nearest", report.score.map { "\(number(Double($0.centroid))) / \(number(Double($0.nearestSamples)))" })
                    row("Faces in view", "\(report.faceCount)")
                    row("Quality / sharpness", "\(number(Double(report.quality))) / \(Int(report.sharpness))")
                    row("Face light / room light", "\(number(Double(report.brightness))) / \(number(report.roomLuma))")
                    row("Yaw / pitch", report.yaw.map { "\(degrees($0)) / \(degrees(report.pitch ?? 0))" })
                    row("Eyes open, left / right", report.eyes.left.map { "\(number($0)) / \(number(report.eyes.right ?? 0))" })
                    row("White glare / patch / tint", report.glare.map { "\(number($0.specularFraction)) / \(number($0.specularConcentration)) / \(number($0.largestSheenPatch))" })
                    row("Device covers / size", report.device.map { "\(number($0.faceCoverage)) / \(number($0.relativeArea))" })
                    row("Analysis", "\(number(report.milliseconds, 1)) ms at \(number(report.framesPerSecond, 0)) fps")
                }
                .font(.callout.monospacedDigit())
            }
            .frame(width: 470)
            VStack(alignment: .leading, spacing: 14) {
                Gauge(title: "Similarity", value: Double(report.score?.value ?? 0), mark: Double(lab.threshold), note: "", isGood: FaceMatcher.isMatch(report.score, threshold: lab.threshold))
                Slider(value: $lab.threshold, in: FaceMatcher.thresholdRange) { Text("Threshold \(number(Double(lab.threshold)))").monospacedDigit() }
                Divider()
                Picker("Liveness", selection: $lab.strictness) { ForEach(LivenessStrictness.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.segmented)
                cue(.glare, $lab.tuning.glare.level)
                cue(.device, $lab.tuning.device.level)
                cue(.depth, $lab.tuning.depth.level)
                cue(.parallax, $lab.tuning.parallax.level)
                cue(.blink, $lab.tuning.blink.level)
                HStack {
                    Text("Sliders here don't change the app's settings.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") { lab.tuning = .standard }.controlSize(.small)
                }
            }
            .frame(width: 310)
        }
        .padding(18)
        .fixedSize()
        .onAppear { lab.start() }
        .onDisappear { lab.stop() }
    }

    private func cue(_ cue: LivenessCue, _ level: Binding<Float>) -> some View {
        let status = report.statuses[cue] ?? CueStatus(), rule = lab.tuning.rule(for: cue)
        return VStack(alignment: .leading, spacing: 2) {
            Gauge(
                title: "\(cue.title) (\(cue.role == .deny ? "denies" : "confirms"))", value: Double(status.reading.level), mark: Double(rule.level),
                note: status.reading.confidence == 0 ? "no opinion" : "\(min(status.framesCounted, 99)) of \(rule.frames)",
                isGood: cue.role == .deny ? !status.hasFired : status.hasFired, isLoud: status.hasFired
            )
            Slider(value: level, in: 0.02...1) { Text("\(cue.title) level") }.labelsHidden().controlSize(.mini)
        }
    }

    private func row(_ title: String, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "–")
        }
    }

    private func number(_ value: Double, _ digits: Int = 2) -> String { value.formatted(.number.precision(.fractionLength(digits))) }
    private func degrees(_ radians: Double) -> String { "\(Int((radians * 180 / .pi).rounded()))°" }

    private var verdict: String {
        switch report.verdict {
        case .searching(.looking): "Looking for a face"
        case .searching(.comparing): "Comparing"
        case .searching(.awaitingLiveness): "Recognized. Waiting for a blink or turn"
        case .accepted(let a): "Accepted\(a.confirmedBy.map { " by \($0.title.lowercased())" } ?? "")"
        case .rejected(.spoofSuspected(let cue)): "Denied by \(cue.title.lowercased())"
        case .rejected(let reason): reason.message
        }
    }

    private var verdictColor: Color {
        switch report.verdict {
        case .accepted: .green
        case .rejected: .red
        case .searching: .primary
        }
    }
}

private struct Gauge: View {
    let title: String, value: Double, mark: Double, note: String, isGood: Bool
    var isLoud = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(note).foregroundStyle(.secondary)
                Text(value, format: .number.precision(.fractionLength(2)))
            }
            .font(.callout.monospacedDigit())
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(!isLoud ? AnyShapeStyle(.secondary) : isGood ? AnyShapeStyle(.green) : AnyShapeStyle(.red))
                        .frame(width: geometry.size.width * min(1, max(0, value)))
                    Rectangle().fill(.primary).frame(width: 2).offset(x: geometry.size.width * min(1, mark) - 1)
                }
            }
            .frame(height: 7)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Landmarks over the mirrored preview.
private struct LandmarkOverlay: View {
    let report: FaceLabController.Report

    var body: some View {
        Canvas { context, size in
            guard report.imageSize.width > 0 else { return }
            let scale = max(size.width / report.imageSize.width, size.height / report.imageSize.height)
            let offset = CGPoint(x: (size.width - report.imageSize.width * scale) / 2, y: (size.height - report.imageSize.height * scale) / 2)
            func place(_ p: CGPoint) -> CGPoint { CGPoint(x: size.width - (p.x * scale + offset.x), y: p.y * scale + offset.y) }
            if let box = report.box {
                let a = place(CGPoint(x: box.maxX, y: box.minY)), b = place(CGPoint(x: box.minX, y: box.maxY))
                context.stroke(Path(roundedRect: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), cornerRadius: 6), with: .color(.yellow), lineWidth: 1.5)
            }
            for point in report.points {
                let p = place(point)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(.green))
            }
        }
        .accessibilityHidden(true)
    }
}
