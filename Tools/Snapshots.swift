// Renders the app's screens to PNG files with sample data, without showing a
// window, using the camera, or touching real settings. Run by scripts/snapshots.sh.
import AppKit
import CryptoKit
import GlanceCore
import LocalAuthentication
import SwiftUI

/// An unprotected key in memory, for sample data only.
nonisolated final class SampleKeyStore: SessionKeyStore {
    let name = "Secure Enclave (Touch ID protected)"
    private let key = SymmetricKey(size: .bits256)
    func hasKey() -> Bool { true }
    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey { key }
    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey { key }
    func deleteKey() throws {}
}

@main
enum Snapshots {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let output = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        app.applicationIconImage = NSImage(contentsOfFile: CommandLine.arguments[2])
        Task {
            do { try await run(to: output) } catch {
                print("Snapshots failed: \(error)")
                exit(1)
            }
            exit(0)
        }
        app.run()
    }

    private static func run(to output: URL) async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "glance-snapshots-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // A path as the suite name keeps the file out of the user's Preferences folder.
        guard let defaults = UserDefaults(suiteName: scratch.appending(path: "preferences").path) else { return }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let model = AppModel(directory: scratch, defaults: defaults, keyStore: SampleKeyStore(), updates: try sampleUpdates(defaults)) { _ in LAContext() }

        for step in OnboardingView.Step.allCases {
            try await save(OnboardingView(model: model, onFinish: {}, startAt: step), "setup-\(step.rawValue + 1)-\(step)", to: output)
        }

        try await model.session.authorize(reason: "")
        try addSamples(to: model)
        for dark in [false, true] {
            for section in SettingsSection.allCases {
                let navigation = SettingsNavigation()
                navigation.section = section
                let view = SettingsView(model: model, navigation: navigation, openFaceLab: {}, onErased: {})
                try await save(view, "settings-\(section.rawValue)\(dark ? "-dark" : "")", to: output, size: CGSize(width: 780, height: 900), dark: dark)
            }
        }
        // With another notch app running this shows the hint about it, and no island.
        model.settings.values.island.isOn = true
        for section in [SettingsSection.island, .media, .levels, .battery] {
            let navigation = SettingsNavigation()
            navigation.section = section
            let view = SettingsView(model: model, navigation: navigation, openFaceLab: {}, onErased: {})
            try await save(view, "settings-\(section.rawValue)-on", to: output, size: CGSize(width: 780, height: section == .levels ? 1500 : section == .battery ? 1150 : section == .island ? 2150 : 1650))
        }
        model.settings.values.island.isOn = false
        await model.updates.check()
        let about = SettingsNavigation()
        about.section = .about
        try await save(
            SettingsView(model: model, navigation: about, openFaceLab: {}, onErased: {}), "settings-about-update", to: output, size: CGSize(width: 780, height: 900)
        )
        try await save(PasswordSheet(model: model), "password", to: output)
        try await save(UpdateQuestion(model: model, onDone: {}), "update-question", to: output)
        try await save(FaceLabView(lab: FaceLabController(model: model)), "face-lab", to: output)
        try saveMenuBarIcons(to: output.appending(path: "menu-bar.png"))
    }

    /// Finds a made-up version without connecting to anything.
    private static func sampleUpdates(_ defaults: UserDefaults) throws -> Updater {
        let key = Curve25519.Signing.PrivateKey(), address = URL(string: "https://example.invalid/")!
        let file = try JSONEncoder().encode(SignedUpdate(UpdateManifest(
            bundleID: "sample", version: "1.2.0", minimumSystem: "15.0", archive: address, size: 1, sha256: String(repeating: "0", count: 64), page: address
        ), key: key))
        return Updater(source: UpdateSource(
            feed: address, publicKey: key.publicKey.rawRepresentation, version: "1.1.0", bundleID: "sample", system: "15.0.0", app: address,
            fetch: { _ in file }, download: { _, _, _ in AsyncThrowingStream { $0.finish() } }, relaunch: { _ in }
        ), defaults: defaults)
    }

    private static func addSamples(to model: AppModel) throws {
        model.settings.values.onboardingComplete = true
        model.settings.values.acceptedDisclaimer = true
        model.settings.values.placesEnabled = true
        for (name, count, days) in [("Me", 18, 0.1), ("With glasses", 14, 3.0)] {
            let samples = (0..<count).compactMap { i -> FaceSample? in
                guard let embedding = Embedding(raw: (0..<512).map { Float(sin(Double($0 * (i + 3)))) }) else { return nil }
                return FaceSample(embedding: embedding, pose: EnrollmentPose.allCases[i % 9], quality: 0.8)
            }
            try model.identities.save(FaceIdentity(
                name: name, samples: samples, modelID: ArcFaceEmbedder.currentModelID, lastUnlockAt: Date().addingTimeInterval(-days * 86_400)
            ))
        }
        let password = SecretBuffer(utf8: "sample only")
        try model.vault.storePassword(password)
        password.wipe()
        model.statusChanged()
    }

    private static func save(_ view: some View, _ name: String, to folder: URL, size: CGSize? = nil, dark: Bool = false) async throws {
        let host = NSHostingController(rootView: view)
        // Never ordered in, so nothing appears on screen.
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.title = name.hasPrefix("setup") ? "Set Up Glance" : name.hasPrefix("settings") ? "Glance Settings" : name == "face-lab" ? "Face Lab" : "Glance"
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if let size { window.setContentSize(size) }
        // Let tasks and onAppear run and layout settle.
        for _ in 0..<4 {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
        }
        guard let frame = window.contentView?.superview ?? window.contentView, let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
        window.contentViewController = nil
        window.close()
    }

    private static func saveMenuBarIcons(to file: URL) throws {
        let states: [Readiness] = [.ready, .paused(.pausedIndefinitely), .sessionLocked, .permissionMissing, .turnedOff]
        let scale: CGFloat = 6, side = 18 * scale
        let image = NSImage(size: NSSize(width: side * CGFloat(states.count) + 40, height: side + 20), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (i, state) in states.enumerated() {
                MenuBarIcon.image(for: state).draw(in: CGRect(x: 20 + side * CGFloat(i), y: 10, width: side, height: side))
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return }
        try bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
}
