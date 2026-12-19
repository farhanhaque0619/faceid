import GlanceCore
import SwiftUI

struct IdentitySettings: View {
    let model: AppModel
    @State private var capturing: CaptureRequest?
    @State private var deleting: FaceIdentity?

    var body: some View {
        if !model.session.isAuthorized {
            Section {
                LockedNotice(model: model, text: "Enrolled faces are encrypted. Authorize with Touch ID to see or change them.")
            }
        } else {
            Section {
                if let problem = model.identities.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if model.identities.identities.isEmpty, model.identities.problem == nil { Text("No faces yet. Face unlock stays off until you add one.").foregroundStyle(.secondary) }
                ForEach(model.identities.identities) { identity in
                    IdentityRow(identity: identity) { save($0) } onCapture: { capturing = CaptureRequest(replacing: identity) } onDelete: { deleting = identity }
                }
            } footer: {
                Text("Add another person, or the same person with glasses, a beard or in different light. Anyone listed here can unlock this Mac as you.")
            }
            Section { Button("Add a Face…") { capturing = CaptureRequest(replacing: nil) }.disabled(model.identities.problem != nil) }
                .sheet(item: $capturing) { CaptureSheet(model: model, request: $0) }
                .confirmationDialog("Delete \u{201C}\(deleting?.name ?? "")\u{201D}?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { identity in
                    Button("Delete Face", role: .destructive) { attempt { try model.identities.delete(identity.id) } }
                } message: { _ in Text("This can't be undone. To use this face again, capture it again.") }
        }
    }

    private func save(_ identity: FaceIdentity) { attempt { try model.identities.save(identity) } }
    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { model.alert = error.localizedDescription }
        model.statusChanged()
    }
}

struct LockedNotice: View {
    let model: AppModel, text: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Authorize with Touch ID…") { model.authorize() }.buttonStyle(.borderedProminent).disabled(model.session.isAuthorizing)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }
}

private struct IdentityRow: View {
    let identity: FaceIdentity
    let onSave: (FaceIdentity) -> Void, onCapture: () -> Void, onDelete: () -> Void
    @State private var name: String
    @FocusState private var isEditing: Bool

    init(identity: FaceIdentity, onSave: @escaping (FaceIdentity) -> Void, onCapture: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.identity = identity
        self.onSave = onSave
        self.onCapture = onCapture
        self.onDelete = onDelete
        _name = State(initialValue: identity.name)
    }

    private var usesOldModel: Bool { identity.modelID != ArcFaceEmbedder.currentModelID }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                TextField("Name", text: $name).labelsHidden().textFieldStyle(.plain).fontWeight(.medium).focused($isEditing)
                    .onSubmit(rename)
                    .onChange(of: isEditing) { _, editing in if !editing { rename() } }
                    .accessibilityLabel("Name of this face")
                Text(detail).font(.callout).foregroundStyle(usesOldModel ? .orange : .secondary)
            }
            Spacer()
            Menu {
                Button("Rename") { isEditing = true }
                Button("Capture Again…", action: onCapture)
                Divider()
                Button("Delete…", role: .destructive, action: onDelete)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More actions for \(identity.name)")
            Toggle("Use \(identity.name) to unlock", isOn: Binding(get: { identity.isEnabled }, set: { on in
                var next = identity
                next.isEnabled = on
                onSave(next)
            })).labelsHidden()
        }
    }

    private var detail: String {
        if usesOldModel { return "Made with an older recognition model. Capture it again to use it." }
        let last = identity.lastUnlockAt.map { "Last unlock \($0.formatted(.relative(presentation: .named)))" } ?? "Not used yet"
        return "Capture quality: \(identity.grade.rawValue) · \(last)"
    }

    private func rename() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return name = identity.name }
        guard trimmed != identity.name else { return }
        var next = identity
        next.name = trimmed
        onSave(next)
    }
}

struct CaptureRequest: Identifiable {
    let id = UUID()
    let replacing: FaceIdentity?
}

/// Adds a face, or replaces the samples of an existing one. Until the new
/// capture is complete and saved, the old one stays untouched.
private struct CaptureSheet: View {
    let model: AppModel, request: CaptureRequest
    @Environment(\.dismiss) private var dismiss
    @State private var controller: EnrollmentController
    @State private var samples: [FaceSample] = []
    @State private var name: String

    init(model: AppModel, request: CaptureRequest) {
        self.model = model
        self.request = request
        _controller = State(initialValue: EnrollmentController(scanner: model.coordinator.scanner))
        _name = State(initialValue: request.replacing?.name ?? "")
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(request.replacing.map { "Capture \u{201C}\($0.name)\u{201D} again" } ?? "Add a face").font(.title2.bold())
            CaptureView(controller: controller, diameter: 220)
            if !samples.isEmpty { TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 240).onSubmit(save) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if controller.problem != nil { Button("Try Again", action: start) }
                Spacer()
                Button("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(samples.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear(perform: start)
        .onDisappear { controller.stop() }
    }

    private func start() {
        controller.onComplete = { samples = $0 }
        controller.start(camera: CameraPreference(primaryID: model.settings.values.cameraID, externalID: model.settings.values.externalCameraID))
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !samples.isEmpty, !trimmed.isEmpty else { return }
        let old = request.replacing
        let identity = FaceIdentity(
            id: old?.id ?? UUID(), name: trimmed, samples: samples, isEnabled: old?.isEnabled ?? true,
            modelID: ArcFaceEmbedder.currentModelID, lastUnlockAt: old?.lastUnlockAt
        )
        do { try model.identities.save(identity) } catch { model.alert = error.localizedDescription }
        model.statusChanged()
        dismiss()
    }
}
