import AppKit
import GlanceCore
import os

nonisolated enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "Glance"
    /// Outcomes and errors only. Never log scores tied to a name, embeddings,
    /// images, passwords, or lengths of passwords.
    static let app = Logger(subsystem: subsystem, category: "app")
    static let unlock = Logger(subsystem: subsystem, category: "unlock")
    static let camera = Logger(subsystem: subsystem, category: "camera")
}

nonisolated enum AppPaths {
    static var support: URL {
        URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Glance", directoryHint: .isDirectory)
    }
}

/// Persisted preferences. Changes save immediately and apply live.
@Observable
final class SettingsStore {
    private static let key = "preferences"
    @ObservationIgnored private let defaults: UserDefaults

    var values: Preferences {
        didSet {
            guard values != oldValue else { return }
            if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: Self.key) }
            onChange?(oldValue, values)
        }
    }
    @ObservationIgnored var onChange: ((_ old: Preferences, _ new: Preferences) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
    }

    func reset() { values = Preferences() }
}

/// Unlock history on disk: timestamps and outcomes, nothing else.
@Observable
final class HistoryStore {
    private(set) var history: UnlockHistory
    @ObservationIgnored private let file: URL

    init(directory: URL) {
        file = directory.appending(path: "history.json")
        history = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(UnlockHistory.self, from: $0) } ?? UnlockHistory()
    }

    func record(_ outcome: UnlockOutcome) {
        history.record(outcome)
        Log.unlock.notice("outcome: \(outcome.rawValue, privacy: .public)")
        save()
    }

    func clear() {
        history.clear()
        try? FileManager.default.removeItem(at: file)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
