import GlanceCore
import SwiftUI

/// The guided nine-pose capture: a round mirror inside a ring of eight arcs that
/// fill as each direction is captured.
struct CaptureView: View {
    let controller: EnrollmentController
    var diameter: CGFloat = 250

    private var snapshot: EnrollmentController.Snapshot { controller.snapshot }

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                CameraPreview(session: controller.camera.session)
                    .background(.black)
                    .clipShape(Circle())
                    .frame(width: diameter, height: diameter)
                    .overlay { if snapshot.isComplete { CompletedMark() } }
                PoseRing(counts: snapshot.counts, next: nextPose, turn: snapshot.turn)
                    .frame(width: diameter + 44, height: diameter + 44)
            }
            VStack(spacing: 6) {
                Text(message)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: message)
                    .frame(minHeight: 28)
                ProgressView(value: snapshot.progress)
                    .frame(width: 220)
                    .accessibilityLabel("Capture progress")
                Text("\(filled) of 9 angles").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .onChange(of: message) { _, new in AccessibilityNotification.Announcement(new).post() }
    }

    private var filled: Int { EnrollmentPose.allCases.count { (snapshot.counts[$0] ?? 0) >= EnrollmentCollector.samplesPerPose } }
    private var nextPose: EnrollmentPose? { EnrollmentPose.allCases.first { (snapshot.counts[$0] ?? 0) < EnrollmentCollector.samplesPerPose } }
    private var message: String { controller.problem ?? snapshot.hint.message }
}

private struct CompletedMark: View {
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.45))
            Image(systemName: "checkmark").font(.system(size: 64, weight: .semibold)).foregroundStyle(.white)
        }
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}

/// One arc per direction, where the user's mirror image will be looking.
private struct PoseRing: View {
    let counts: [EnrollmentPose: Int]
    let next: EnrollmentPose?
    let turn: SIMD2<Float>?

    var body: some View {
        GeometryReader { geometry in
            let radius = geometry.size.width / 2 - 8
            ZStack {
                ForEach(EnrollmentPose.directional, id: \.self) { pose in
                    let share = CGFloat(counts[pose] ?? 0) / CGFloat(EnrollmentCollector.samplesPerPose)
                    Arc(center: angle(of: pose), width: 37).stroke(track(pose), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    Arc(center: angle(of: pose), width: 37 * share)
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .opacity(share > 0 ? 1 : 0)
                        .animation(.spring(duration: 0.4, bounce: 0.15), value: share)
                }
                if let turn {
                    // Follows the head, so it's clear which way counts as "further".
                    let length = min(1, CGFloat((turn * turn).sum().squareRoot()))
                    Circle().fill(.primary)
                        .frame(width: 9, height: 9)
                        .offset(x: CGFloat(turn.x) / max(1, magnitude(turn)) * (radius - 14), y: -CGFloat(turn.y) / max(1, magnitude(turn)) * (radius - 14))
                        .opacity(0.35 + 0.65 * length)
                        .animation(.linear(duration: 0.08), value: turn)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("Angles captured")
        .accessibilityValue("\(EnrollmentPose.directional.count { (counts[$0] ?? 0) >= EnrollmentCollector.samplesPerPose }) of 8 directions")
    }

    private func magnitude(_ v: SIMD2<Float>) -> CGFloat { CGFloat((v * v).sum().squareRoot()) }
    private func track(_ pose: EnrollmentPose) -> Color { pose == next ? .accentColor.opacity(0.55) : .primary.opacity(0.12) }

    private func angle(of pose: EnrollmentPose) -> Angle {
        guard let direction = pose.direction else { return .zero }
        return .radians(atan2(-Double(direction.y), Double(direction.x)))
    }

    private struct Arc: Shape {
        let center: Angle
        var width: Double
        var animatableData: Double { get { width } set { width = newValue } }

        func path(in rect: CGRect) -> Path {
            Path { path in
                path.addArc(
                    center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2 - 8,
                    startAngle: center - .degrees(width / 2), endAngle: center + .degrees(width / 2), clockwise: false
                )
            }
        }
    }
}
