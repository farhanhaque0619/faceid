import GlanceCore
import SwiftUI

/// Reads a secure field straight into erasable memory. The text never enters
/// SwiftUI state, where copies would linger for as long as the view does.
final class PasswordReader {
    fileprivate weak var field: NSSecureTextField?

    func take() -> SecretBuffer {
        defer { clear() }
        return SecretBuffer(utf8: field?.stringValue ?? "")
    }

    func clear() { field?.stringValue = "" }
    func focus() { field?.window?.makeFirstResponder(field) }
}

struct PasswordField: NSViewRepresentable {
    let reader: PasswordReader
    @Binding var isEmpty: Bool
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> NSSecureTextField {
        let field = NSSecureTextField()
        field.placeholderString = "Mac password"
        field.font = .systemFont(ofSize: 15)
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.contentType = .password
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit)
        field.cell?.sendsActionOnEndEditing = false
        field.setAccessibilityLabel("Mac password")
        reader.field = field
        return field
    }

    func updateNSView(_ field: NSSecureTextField, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PasswordField
        init(_ parent: PasswordField) { self.parent = parent }
        @objc func submit() { if !parent.isEmpty { parent.onSubmit() } }
        func controlTextDidChange(_ notification: Notification) {
            parent.isEmpty = (notification.object as? NSTextField)?.stringValue.isEmpty ?? true
        }
    }
}

/// Enter, check and store the Mac password. Used in setup and in Settings.
struct PasswordEntry: View {
    let model: AppModel
    var buttonTitle = "Check and Save"
    let onStored: () -> Void

    @State private var reader = PasswordReader()
    @State private var isEmpty = true
    @State private var isChecking = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 12) {
            PasswordField(reader: reader, isEmpty: $isEmpty, onSubmit: submit)
                .frame(width: 280)
                .disabled(isChecking)
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: submit) {
                if isChecking { ProgressView().controlSize(.small) } else { Text(buttonTitle) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isEmpty || isChecking)
        }
        .onAppear { DispatchQueue.main.async { reader.focus() } }
        .onDisappear { reader.clear() }
    }

    private func submit() {
        let password = reader.take()
        isEmpty = true
        isChecking = true
        problem = nil
        Task {
            let result = await model.storePassword(password)
            isChecking = false
            switch result {
            case .stored: return onStored()
            case .incorrect: problem = "That isn't your Mac password. Try again."
            case .failed(let reason): problem = reason
            }
            reader.focus()
        }
    }
}
