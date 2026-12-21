import AVFoundation
import GlanceCore
import SwiftUI

/// First-run setup. The order matters: the trade-off is explained and accepted
/// before anything is asked for.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, permissions, camera, capture, name, password, island, done }

    let model: AppModel
    let onFinish: () -> Void
    @State private var step = Step.welcome
    @State private var enrollment: EnrollmentController
    @State private var samples: [FaceSample] = []
    @State private var accepted = false
    @State private var name = ""
    @State private var isSaving = false
    @State private var problem: String?

    init(model: AppModel, onFinish: @escaping () -> Void, startAt: Step = .welcome) {
        self.model = model
        self.onFinish = onFinish
        _step = State(initialValue: startAt)
        _enrollment = State(initialValue: EnrollmentController(scanner: model.coordinator.scanner))
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome: welcome
                case .permissions: permissions
                case .camera: camera
                case .capture: capture
                case .name: nameStep
                case .password: password
                case .island: island
                case .done: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 44)
            .transition(.opacity)
            footer
        }
        .frame(width: 620, height: 600)
        .background(.background)
        .animation(.easeInOut(duration: 0.22), value: step)
        .onDisappear { enrollment.stop() }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84).accessibilityHidden(true)
            Text("Unlock your Mac with a glance").font(.largeTitle.bold()).multilineTextAlignment(.center)
            Text("Glance recognizes your face with the webcam and types your password at the lock screen for you.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 11) {
                Text("Before you decide").font(.headline)
                Fact("It is less secure than Touch ID or your password alone.", "shield.lefthalf.filled.slash",
                     "Your webcam sees a flat picture and has no depth sensor. This isn't Face ID.")
                Fact("A video of you may fool it.", "play.rectangle", "It turns away printed photos and photos on a phone in most cases, not a good video.")
                Fact("It stores your Mac password.", "key", "Encrypted, on this Mac only, with a key that Touch ID protects.")
                Fact("Your face and password stay on your Mac.", "wifi.slash", "No account, no analytics, no uploads. Camera pictures are never saved.")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.10), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.orange.opacity(0.35)) }
            Toggle("I understand that Glance trades some security for convenience", isOn: $accepted)
        }
    }

    private var permissions: some View {
        VStack(spacing: 22) {
            Heading("Two permissions", "Glance can't work without these. You can take them back at any time in System Settings.")
            PermissionRow(
                title: "Camera", symbol: "camera", isGranted: model.permissions.hasCamera,
                reason: "To see your face. The camera is on only during a scan, and its light shows you when.",
                action: model.permissions.camera == .notDetermined ? "Allow…" : "Open Settings…"
            ) { Task { await model.permissions.requestCamera() } }
            PermissionRow(
                title: "Accessibility", symbol: "accessibility", isGranted: model.permissions.accessibility,
                reason: "To type your password at the lock screen. Glance types nowhere else. Turn on Glance in the list that opens.",
                action: "Open Settings…"
            ) { model.permissions.requestAccessibility() }
            Label("Touch ID will be requested later, to protect your encryption key.", systemImage: "touchid").font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { model.permissions.refresh() }
    }

    private var camera: some View {
        VStack(spacing: 18) {
            Heading("Choose a camera", "Pick the one that faces you when you unlock your Mac.")
            LiveCameraView(scanner: model.coordinator.scanner, cameraID: model.settings.values.cameraID)
                .frame(width: 400, height: 250)
                .clipShape(.rect(cornerRadius: 14))
            CameraPicker(title: "Camera", selection: Bindable(model.settings).values.cameraID, automatic: "Automatic").frame(width: 320)
        }
    }

    private var capture: some View {
        VStack(spacing: 14) {
            Heading("Show Glance your face", "Follow the prompts and turn your head slowly. Pictures are turned into numbers and discarded at once.")
            CaptureView(controller: enrollment)
            if enrollment.problem != nil { Button("Try Again", action: startCapture) }
        }
        .onAppear(perform: startCapture)
        .onDisappear { enrollment.stop() }
    }

    private var nameStep: some View {
        VStack(spacing: 20) {
            Heading("Name this face", "Your name, or a look such as \u{201C}With glasses\u{201D}. You can add more faces later.")
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).controlSize(.large).font(.title3).frame(width: 280).onSubmit(saveFace)
            Label("Continue to set up encryption with Touch ID.", systemImage: "touchid").font(.callout).foregroundStyle(.secondary)
            if let problem { Label(problem, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red).font(.callout) }
        }
    }

    private var password: some View {
        VStack(spacing: 20) {
            Image(systemName: "key.horizontal.fill").font(.system(size: 34)).foregroundStyle(.tint).accessibilityHidden(true)
            Heading("Your Mac password", "Glance types it for you after it recognizes you. It is encrypted, stored only on this Mac, and never leaves it. macOS checks it now, so a typo can't cause trouble later.")
            PasswordEntry(model: model) { step = .island }
        }
    }

    private var island: some View {
        VStack(spacing: 20) {
            IslandPicture()
            Heading("Your notch can do more", "Music with a player, volume and brightness, batteries, and a timer. Point at the notch to open it. Face unlock works the same without.")
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Bindable(model.settings).values.island.isOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Turn on Dynamic Island").fontWeight(.medium)
                        Text("Shows these in the notch instead of the macOS displays. You can change it in Settings at any time.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                if case .rival = model.island.status { IslandStatusRow(model: model) }
            }
            .padding(14)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        }
    }

    private var done: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(.green).accessibilityHidden(true)
            Heading("You're all set", "Wake your Mac or press Space at the lock screen, look at the camera and blink. Touch ID and your password always keep working.")
            Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Glance at login (recommended)")
                    Text("Glance has to be running to unlock your Mac. It uses next to no power while it waits.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            if model.updates.isAvailable {
                Toggle(isOn: Binding(get: { model.settings.values.updatesAutomatically }, set: {
                    model.settings.values.updatesAutomatically = $0
                    model.settings.values.wasAskedAboutUpdates = true
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep Glance up to date")
                        Text("Asks GitHub once a day for a new version and installs it. Nothing about you is sent.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
            Button {
                finish()
                model.coordinator.lockAndScan()
            } label: { Label("Lock Screen and Try It", systemImage: "lock.fill") }
                .controlSize(.large)
        }
    }

    // MARK: Moving between steps

    private var footer: some View {
        HStack {
            if [.permissions, .camera, .capture].contains(step) { Button("Back", action: back).controlSize(.large) }
            Spacer()
            switch step {
            case .capture, .password: EmptyView()
            case .done: Button("Done", action: finish).buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            default:
                Button(action: next) { if isSaving { ProgressView().controlSize(.small) } else { Text("Continue") } }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(!canContinue)
            }
        }
        .frame(height: 30)
        .overlay { StepDots(count: Step.allCases.count, current: step.rawValue) }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
    }

    private var canContinue: Bool {
        switch step {
        case .welcome: accepted
        case .permissions: model.permissions.isReady
        case .name: !name.trimmingCharacters(in: .whitespaces).isEmpty && !isSaving
        default: true
        }
    }

    private func next() {
        switch step {
        case .welcome:
            model.settings.values.acceptedDisclaimer = true
            step = .permissions
        case .name: saveFace()
        default: step = Step(rawValue: step.rawValue + 1) ?? .done
        }
    }

    private func back() { step = Step(rawValue: step.rawValue - 1) ?? .welcome }

    private func startCapture() {
        enrollment.onComplete = { captured in
            samples = captured
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                if step == .capture { step = .name }
            }
        }
        enrollment.start(camera: CameraPreference(primaryID: model.settings.values.cameraID, externalID: model.settings.values.cameraID))
    }

    private func saveFace() {
        guard canContinue, !samples.isEmpty else { return }
        isSaving = true
        problem = nil
        Task {
            defer { isSaving = false }
            do {
                try await model.session.authorize(reason: "protect your encrypted data")
                guard model.session.isAuthorized else { return }
                try model.identities.save(FaceIdentity(name: name.trimmingCharacters(in: .whitespaces), samples: samples, modelID: ArcFaceEmbedder.currentModelID))
                samples = []
                step = .password
            } catch { problem = error.localizedDescription }
        }
    }

    private func finish() {
        model.settings.values.onboardingComplete = true
        onFinish()
    }
}

// MARK: Pieces

/// The opened notch at the top of a small screen, drawn by the real page.
private struct IslandPicture: View {
    private static let anchor = IslandAnchor(size: CGSize(width: 200, height: 32), hasNotch: true)
    private let sample: IslandPagesModel = {
        let model = IslandPagesModel()
        model.battery = .init(percentage: 82, isPluggedIn: false, isCharging: false, minutesLeft: 312)
        model.devices = [
            DeviceBattery(id: "a", name: "iPhone", kind: .phone, symbol: "iphone", percentage: 75, isRough: true),
            DeviceBattery(id: "b", name: "AirPods", kind: .headphones, symbol: "airpodspro", percentage: 90),
            DeviceBattery(id: "c", name: "Mouse", kind: .mouse, symbol: "magicmouse.fill", percentage: 64),
        ]
        model.pages = IslandPage.allCases
        return model
    }()

    var body: some View {
        let metrics = PageMetrics(anchor: Self.anchor)
        IslandPageView(page: .overview, model: sample, metrics: metrics)
            .frame(width: metrics.size.width, height: metrics.size.height)
            .background(.black, in: .rect(bottomLeadingRadius: 36, bottomTrailingRadius: 36, style: .continuous))
            .padding(.horizontal, 46)
            .padding(.bottom, 26)
            .background(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.85), Color(red: 0.62, green: 0.42, blue: 0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct Heading: View {
    let title: String, detail: String
    init(_ title: String, _ detail: String) { (self.title, self.detail) = (title, detail) }

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 470)
    }
}

private struct Fact: View {
    let title: String, symbol: String, detail: String
    init(_ title: String, _ symbol: String, _ detail: String) { (self.title, self.symbol, self.detail) = (title, symbol, detail) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PermissionRow: View {
    let title: String, symbol: String, isGranted: Bool, reason: String, action: String
    let perform: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).frame(width: 30).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if isGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
            } else {
                Button(action, action: perform)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }
}

private struct StepDots: View {
    let count: Int, current: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(i == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(width: i == current ? 18 : 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}

/// Cameras are listed when the menu appears, so one plugged in later still shows up.
struct CameraPicker: View {
    let title: String
    @Binding var selection: String?
    let automatic: String
    @State private var cameras: [CameraInfo] = []

    var body: some View {
        Picker(title, selection: $selection) {
            Text(automatic).tag(String?.none)
            ForEach(cameras) { Text($0.isContinuity ? "\($0.name) (not usable at the lock screen)" : $0.name).tag(String?.some($0.id)) }
            if let selection, !cameras.contains(where: { $0.id == selection }) { Text("Disconnected camera").tag(String?.some(selection)) }
        }
        .task { cameras = await CameraCatalog.list() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification).receive(on: RunLoop.main)) { _ in Task { cameras = await CameraCatalog.list() } }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification).receive(on: RunLoop.main)) { _ in Task { cameras = await CameraCatalog.list() } }
    }
}
