import GlanceCore
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, identities, security, camera, places, island, media, levels, battery, about

    static let groups: [(String?, [SettingsSection])] = [
        (nil, [.general]), ("Face Unlock", [.identities, .security, .camera, .places]), ("Dynamic Island", [.island, .media, .levels, .battery]), (nil, [.about]),
    ]

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .identities: "Identities"
        case .security: "Security"
        case .camera: "Camera & Display"
        case .places: "Trusted Places"
        case .island: "Notch"
        case .media: "Now Playing"
        case .levels: "Sound & Brightness"
        case .battery: "Battery"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .identities: "person.crop.circle"
        case .security: "lock.shield"
        case .camera: "camera"
        case .places: "mappin.and.ellipse"
        case .island: "capsule.tophalf.filled"
        case .media: "music.note"
        case .levels: "speaker.wave.2"
        case .battery: "battery.100percent"
        case .about: "info.circle"
        }
    }
}

@Observable
final class SettingsNavigation { var section = SettingsSection.general }

struct SettingsView: View {
    @Bindable var model: AppModel
    @Bindable var navigation: SettingsNavigation
    let openFaceLab: () -> Void
    let onErased: () -> Void

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { navigation.section }, set: { if let new = $0 { navigation.section = new } })) {
                ForEach(SettingsSection.groups, id: \.1) { title, sections in
                    Section {
                        ForEach(sections) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    } header: { if let title { Text(title) } }
                }
            }
            .frame(minWidth: 200)
            .navigationSplitViewColumnWidth(min: 200, ideal: 200, max: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Form {
                switch navigation.section {
                case .general: GeneralSettings(model: model)
                case .identities: IdentitySettings(model: model)
                case .security: SecuritySettings(model: model, onErased: onErased)
                case .camera: CameraSettings(model: model)
                case .places: PlacesSettings(model: model)
                case .island: IslandSettings(model: model)
                case .media: MediaSettings(model: model)
                case .levels: LevelSettings(model: model)
                case .battery: BatterySettings(model: model)
                case .about: AboutSettings(model: model, openFaceLab: openFaceLab)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(navigation.section.title)
        }
        .frame(minWidth: 720, minHeight: 500)
        .alert("Glance", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") {}
        } message: { Text(model.alert ?? "") }
        .onAppear { model.permissions.refresh() }
    }
}

/// What Glance is doing right now, with the one action that would fix it.
struct StatusRow: View {
    let model: AppModel

    var body: some View {
        let readiness = model.readiness
        LabeledContent {
            switch readiness {
            case .sessionLocked: Button("Authorize…") { model.authorize() }
            case .paused: Button("Resume") { model.pause(.active) }
            default: EmptyView()
            }
        } label: {
            Label {
                Text(readiness.message)
            } icon: {
                Image(systemName: readiness == .ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(readiness == .ready ? .green : .orange)
            }
        }
    }
}

// MARK: General

struct GeneralSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            StatusRow(model: model)
            Toggle("Face unlock", isOn: $model.preferences.enabled)
            Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                Text("Open at login")
                Text("Glance has to be running to unlock your Mac.")
            }
        }
        if !model.permissions.isReady {
            Section("Permissions") {
                if !model.permissions.hasCamera {
                    LabeledContent("Camera access is off") { Button("Fix…") { Task { await model.permissions.requestCamera() } } }
                }
                if !model.permissions.accessibility {
                    LabeledContent("Accessibility access is off") { Button("Fix…") { model.permissions.requestAccessibility() } }
                }
            }
        }
        Section {
            ForEach(ScanTrigger.allCases, id: \.self) { trigger in
                Toggle(isOn: $model.preferences.triggers[trigger]) {
                    Text(trigger.title)
                    if trigger == .lock { Text("If you lock the Mac while facing it, it will unlock again right away.") }
                    if trigger == .space { Text("macOS may not say which key was pressed. Then the first key after a pause starts a scan.") }
                }
            }
        } header: { Text("Look for my face") } footer: { Text("You can also hover the notch on the lock screen to try again.") }
        Section {
            Slider(value: $model.preferences.scanTimeout, in: Preferences.scanTimeoutRange, step: 1) {
                Text("Keep looking for")
                Text("\(Int(model.settings.values.scanTimeout)) seconds").monospacedDigit()
            }
            Picker("Appearance", selection: $model.preferences.appearance) {
                ForEach(AppearanceChoice.allCases, id: \.self) { Text($0.title) }
            }
        }
    }
}

extension Set where Element == ScanTrigger {
    /// Lets a toggle bind to one member.
    subscript(trigger: ScanTrigger) -> Bool {
        get { contains(trigger) }
        set { if newValue { insert(trigger) } else { remove(trigger) } }
    }
}

// MARK: Camera & Display

struct CameraSettings: View {
    @Bindable var model: AppModel
    @State private var showsPreview = false

    var body: some View {
        Section {
            CameraPicker(title: "Camera", selection: $model.preferences.cameraID, automatic: "Automatic")
            CameraPicker(title: "When the lid is closed", selection: $model.preferences.externalCameraID, automatic: "Automatic")
            Toggle("Show a live picture", isOn: $showsPreview)
            if showsPreview {
                LiveCameraView(scanner: model.coordinator.scanner, cameraID: model.settings.values.cameraID)
                    .frame(height: 240).clipShape(.rect(cornerRadius: 10))
            }
        } header: { Text("Camera") } footer: { Text("If the chosen camera isn't available, Glance uses another one. Faces match best with the camera they were enrolled with.") }
        Section {
            Toggle(isOn: $model.preferences.edgeLight) {
                Text("Edge light")
                Text("Lights the edges of the screen when the room is too dark for the camera.")
            }
            if model.settings.values.edgeLight {
                LabeledContent {
                    HStack {
                        Slider(value: $model.preferences.edgeLightBrightness, in: 0.2...1).accessibilityLabel("Edge light brightness")
                        Button("Preview") { model.edgeLight.preview(brightness: model.settings.values.edgeLightBrightness) }
                    }
                } label: { Text("Brightness") }
            }
        }
        Section {
            Toggle(isOn: $model.preferences.showNotch) {
                Text("Show animations in the notch")
                Text("Macs without a notch get a small floating pill. When off, Glance works invisibly.")
            }
            if model.settings.values.showNotch {
                Picker("Style", selection: $model.preferences.notchStyle) {
                    ForEach(NotchStyle.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                Picker(selection: $model.preferences.notchSize) {
                    ForEach(NotchSize.allCases, id: \.self) { Text($0.title) }
                } label: {
                    Text("Width")
                    Text("The Alcove app widens the notch while the Mac is locked. Match it so the two line up.")
                }
                Button("Preview Animation") { model.notch.preview() }
            }
            Toggle(isOn: $model.preferences.haptics) {
                Text("Trackpad feedback")
                Text("You feel it only while touching a Force Touch trackpad.")
            }
        } header: { Text("Notch") }
    }
}

// MARK: About

struct AboutSettings: View {
    @Bindable var model: AppModel
    let openFaceLab: () -> Void
    @State private var clicks = 0

    var body: some View {
        Section {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 68, height: 68)
                    .onTapGesture {
                        clicks += 1
                        if clicks >= 5 {
                            clicks = 0
                            openFaceLab()
                        }
                    }
                    .accessibilityLabel("Glance icon")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Glance").font(.title2.bold())
                    Text("Version \(model.updates.version)").foregroundStyle(.secondary)
                    Text("Free, under the MIT license").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        Section("What to know") {
            Text("Your face and password never leave your Mac. Glance has no account and no analytics, and it never saves camera pictures. It connects only to GitHub, and only to look for updates.")
            Text("Face unlock is a convenience, not an upgrade in security. A webcam has no depth sensor, and a good video of you may fool it. Touch ID and a strong password remain your real protection.")
            Text("To remove Glance, erase its data under Security, then drag the app to the Trash. It changes nothing in macOS, so nothing is left behind at login.")
        }
        UpdateSection(model: model)
        Section("Credits") {
            Text("Based on the design of Glance by Jonathan Zhou, with parts of its approach reused under the MIT license. Lock screen display adapted from SkyLightWindow by Lakr233 (MIT).")
            Text("Face recognition model: InsightFace MobileFaceNet (w600k_mbf). Its weights are licensed for non-commercial research use.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

struct UpdateSection: View {
    @Bindable var model: AppModel

    var body: some View {
        let updates = model.updates
        Section("Updates") {
            if !updates.isAvailable {
                Text("This copy has no update address, so it never connects to the internet.").foregroundStyle(.secondary)
            } else {
                LabeledContent {
                    switch updates.state {
                    case .checking, .installing: ProgressView().controlSize(.small)
                    case .downloading(let progress): ProgressView(value: progress).frame(width: 140).accessibilityLabel("Download")
                    case .available: Button("Update and Reopen") { Task { await updates.install() } }.buttonStyle(.borderedProminent)
                    case .failed(_, let page?):
                        Button("Open Download Page") { NSWorkspace.shared.open(page) }
                        Button("Try Again") { Task { await updates.check() } }
                    default: Button("Check for Updates") { Task { await updates.check() } }
                    }
                } label: {
                    Text(title)
                    if let detail { Text(detail) }
                }
                Toggle(isOn: Binding(get: { model.settings.values.updatesAutomatically }, set: {
                    model.settings.values.updatesAutomatically = $0
                    model.settings.values.wasAskedAboutUpdates = true
                })) {
                    Text("Update automatically")
                    Text("Checks once a day and installs when that doesn\u{2019}t interrupt you: at start, once your Touch ID session has ended, or a day later just after you unlock. Then macOS asks for Touch ID once, for face unlock.")
                }
                Toggle(isOn: Binding(get: { model.settings.values.checkForUpdates || model.settings.values.updatesAutomatically }, set: { model.settings.values.checkForUpdates = $0 })) {
                    Text("Check once a day")
                    Text("Downloads one small file from GitHub with the latest version number. Nothing about you or this Mac is sent.")
                }
                .disabled(model.settings.values.updatesAutomatically)
            }
        }
    }

    private var title: String {
        switch model.updates.state {
        case .idle: "Glance \(model.updates.version)"
        case .checking: "Checking…"
        case .upToDate: "Glance is up to date"
        case .needsSystem: "A new version is out"
        case .available(let update): "Glance \(update.version) is available"
        case .downloading: "Downloading…"
        case .installing: "Installing…"
        case .failed: "The update didn't work"
        }
    }

    private var detail: String? {
        switch model.updates.state {
        case .needsSystem(let system): "It needs macOS \(system) or later."
        case .available where model.settings.values.updatesAutomatically: "It installs by itself at the next good moment. Or install it now: Glance checks its signature and reopens."
        case .available: "Glance downloads it, checks its signature and reopens. Your faces, password and settings stay."
        case .failed(let message, _): message
        default: nil
        }
    }
}
