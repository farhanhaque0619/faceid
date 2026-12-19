import GlanceCore
import SwiftUI

struct SecuritySettings: View {
    @Bindable var model: AppModel
    let onErased: () -> Void
    @State private var asksLivenessOff = false
    @State private var asksNever = false
    @State private var asksErase = false
    @State private var asksDeletePassword = false
    @State private var entersPassword = false
    @State private var showsHistory = false

    var body: some View {
        recognition
        session
        password
        Section {
            Picker("Pause after", selection: $model.preferences.maxFailures) {
                ForEach(Array(Preferences.failureRange), id: \.self) { Text("\($0) failed scans") }
            }
            Picker("For", selection: $model.preferences.cooldownMinutes) {
                ForEach(Preferences.cooldownChoices, id: \.self) { Text($0 == 60 ? "1 hour" : $0 == 1 ? "1 minute" : "\($0) minutes") }
            }
        } header: { Text("Failed scans") } footer: { Text("During the pause, use Touch ID or your password. Nobody being in view doesn't count as a failure.") }
        data
    }

    // MARK: Recognition

    private var recognition: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Match strictness") { Text(model.settings.values.threshold, format: .number.precision(.fractionLength(2))).monospacedDigit() }
                Slider(value: $model.preferences.threshold, in: FaceMatcher.thresholdRange, step: 0.01) { Text("Match strictness") } minimumValueLabel: {
                    Text("Easier")
                } maximumValueLabel: { Text("Stricter") }
                    .labelsHidden().font(.callout)
                Text(thresholdAdvice).font(.callout).foregroundStyle(model.settings.values.threshold < 0.55 ? .orange : .secondary)
            }
            Picker("Liveness check", selection: Binding(get: { model.settings.values.strictness }, set: { new in
                if new == .off { asksLivenessOff = true } else { model.settings.values.strictness = new }
            })) { ForEach(LivenessStrictness.allCases, id: \.self) { Text($0.title) } }
                .pickerStyle(.segmented)
            Label {
                Text(model.settings.values.strictness.summary)
            } icon: {
                Image(systemName: model.settings.values.strictness == .off ? "exclamationmark.triangle.fill" : "info.circle")
            }
            .font(.callout)
            .foregroundStyle(model.settings.values.strictness == .off ? .orange : .secondary)
        } header: { Text("Recognition") } footer: {
            Text("These checks stop printed photos and photos on a phone in most cases. They don't reliably stop a video of you.")
        }
        .alert("Turn off liveness checks?", isPresented: $asksLivenessOff) {
            Button("Turn Off", role: .destructive) { model.settings.values.strictness = .off }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Anyone holding up a photo of you will be able to unlock this Mac.") }
    }

    private var thresholdAdvice: String {
        switch model.settings.values.threshold {
        case ..<0.55: "Too easy for most people. Someone who looks like you may get in."
        case ..<0.60: "Recognizes you more readily, with a higher chance of accepting someone else."
        case ...0.68: "Recommended."
        default: "Harder to fool, but you'll be turned away more often, for example in poor light."
        }
    }

    // MARK: Session

    private var session: some View {
        Section {
            if model.session.isAuthorized {
                LabeledContent("Session is authorized") { Button("Lock Now") { model.session.lock() } }
            } else {
                LabeledContent("Session is locked") { Button("Authorize…") { model.authorize() }.disabled(model.session.isAuthorizing) }
            }
            Picker("Lock when unused for", selection: Binding(get: { model.settings.values.idleLockMinutes }, set: { new in
                if new == 0 { asksNever = true } else { model.settings.values.idleLockMinutes = new }
            })) { ForEach(Preferences.idleChoices, id: \.self) { Text(Self.idleTitle($0)) } }
            if model.settings.values.idleLockMinutes == 0 {
                Label("Face unlock stays available until you quit Glance or lock the session yourself.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            Toggle("Ask for Touch ID when Glance opens", isOn: $model.preferences.authorizeAtLaunch)
        } header: { Text("Session") } footer: {
            Text("Glance can use your password only after you authorize with Touch ID or your Mac password. Every face unlock restarts the countdown.")
        }
        .alert("Never lock the session?", isPresented: $asksNever) {
            Button("Never Lock", role: .destructive) { model.settings.values.idleLockMinutes = 0 }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The key to your stored password will stay in memory for as long as Glance runs. If your Mac is left alone for days, face unlock will still work for anyone who can fool it.") }
    }

    private static func idleTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Never"
        case ..<60: "\(minutes) minutes"
        case 60: "1 hour"
        case ..<1440: "\(minutes / 60) hours"
        case 1440: "1 day"
        default: "\(minutes / 1440) days"
        }
    }

    // MARK: Password

    private var password: some View {
        Section {
            if model.settings.values.passwordNeedsReentry {
                Label("The stored password didn't unlock your Mac. Glance won't use it until you enter it again.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            LabeledContent(model.hasPassword ? "Your Mac password is stored, encrypted" : "No password stored") {
                Button(model.hasPassword ? "Change…" : "Enter…") { entersPassword = true }.disabled(!model.session.isAuthorized)
                if model.hasPassword { Button("Delete…") { asksDeletePassword = true } }
            }
            LabeledContent("Encryption key") { Text(model.vault.keyStoreName).foregroundStyle(.secondary) }
        } header: { Text("Password") } footer: { if !model.session.isAuthorized { Text("Authorize the session to change the password.") } }
        .sheet(isPresented: $entersPassword) { PasswordSheet(model: model) }
        .confirmationDialog("Delete the stored password?", isPresented: $asksDeletePassword) {
            Button("Delete Password", role: .destructive) { model.deletePassword() }
        } message: { Text("Face unlock stays off until you enter it again. Your Mac password itself doesn't change.") }
    }

    // MARK: Data

    private var data: some View {
        Section {
            LabeledContent("Unlock history") { Button("Show…") { showsHistory = true } }
            LabeledContent {
                Button("Erase All Data…", role: .destructive) { asksErase = true }
            } label: {
                Text("Start over")
                Text("Removes every face, the password, the key, the history and all settings.")
            }
        } header: { Text("Your data") } footer: { Text("Your face and password never leave your Mac.") }
        .sheet(isPresented: $showsHistory) { HistorySheet(store: model.history) }
        .confirmationDialog("Erase everything Glance has stored?", isPresented: $asksErase) {
            Button("Erase All Data", role: .destructive) {
                model.eraseEverything()
                onErased()
            }
        } message: { Text("This happens immediately and can't be undone. Your Mac, its password and Touch ID aren't affected.") }
    }
}

struct PasswordSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Heading("Enter your Mac password", "macOS checks it, then Glance encrypts it and stores it on this Mac only.")
            PasswordEntry(model: model) { dismiss() }
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .frame(width: 420)
    }
}

private struct HistorySheet: View {
    let store: HistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var asksClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Unlock history").font(.title2.bold())
            Text("Times and results only. Glance never records pictures or who was seen.").foregroundStyle(.secondary)
            if store.history.entries.isEmpty {
                ContentUnavailableView("Nothing yet", systemImage: "clock")
            } else {
                Table(store.history.entries) {
                    TableColumn("When") { Text($0.date, format: .dateTime.day().month().year().hour().minute().second()).monospacedDigit() }.width(190)
                    TableColumn("Result") { entry in
                        Label(entry.outcome.title, systemImage: entry.outcome == .unlocked ? "lock.open" : entry.outcome.isFailure ? "xmark.circle" : "minus.circle")
                    }
                }
            }
            HStack {
                Button("Clear History…") { asksClear = true }.disabled(store.history.entries.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500, height: 440)
        .confirmationDialog("Clear the unlock history?", isPresented: $asksClear) { Button("Clear", role: .destructive) { store.clear() } }
    }
}
