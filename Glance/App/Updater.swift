import AppKit
import GlanceCore

/// Finds and installs new versions. Together with `UpdateInstaller` this is the app's
/// only network code.
///
/// A check downloads one small file. The request carries no identifier, no cookies
/// and no data. Nothing is installed until you press the button, and then only what
/// the publisher signed. If any step fails, the version you have stays as it is.
/// Only if you turned on automatic updates, `AppModel` presses the button for you.
@Observable
final class Updater {
    enum State: Equatable {
        case idle, checking, upToDate
        case needsSystem(String)
        case available(UpdateManifest)
        case downloading(Double)
        case installing
        /// With the download page, once a check has found one.
        case failed(String, page: URL?)
    }

    private(set) var state = State.idle {
        didSet {
            guard state != oldValue, case .available = state else { return }
            foundAt = Date()
            onFound?()
        }
    }
    @ObservationIgnored var onFound: (() -> Void)?
    @ObservationIgnored private(set) var foundAt: Date?
    static let lastCheckKey = "lastUpdateCheck"
    @ObservationIgnored private var lastCheck: Date?
    /// Replacing and reopening the app at the lock screen would leave the Mac without
    /// face unlock until you sign in to Glance again.
    @ObservationIgnored var isScreenLocked: () -> Bool = { false }

    private let source: UpdateSource
    private let defaults: UserDefaults
    var version: String { source.version }
    /// False in copies built without an update address. Those never connect.
    var isAvailable: Bool { source.feed != nil && source.publicKey != nil }
    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    init(source: UpdateSource = .live, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        lastCheck = defaults.object(forKey: Self.lastCheckKey) as? Date
    }

    /// Piggybacks on launches and unlocks, so there's no timer.
    func checkIfDue(enabled: Bool) {
        guard enabled, isAvailable, lastCheck.map({ Date().timeIntervalSince($0) > 86_400 }) ?? true else { return }
        if case .available = state { return }
        Task { await check() }
    }

    func check() async {
        guard let feed = source.feed, let key = source.publicKey, !isBusy else { return }
        state = .checking
        do {
            let update = try SignedUpdate.open(try await source.fetch(feed), publicKey: key)
            switch UpdatePolicy.decide(update, bundleID: source.bundleID, version: source.version, system: source.system) {
            case .install: state = .available(update)
            case .upToDate: state = .upToDate
            case .needsSystem(let system): state = .needsSystem(system)
            case .refuse: throw SignedUpdate.Problem.malformed
            }
            lastCheck = Date()
            defaults.set(lastCheck, forKey: Self.lastCheckKey)
        } catch is SignedUpdate.Problem {
            state = .failed("The update information isn't signed correctly, so Glance ignored it.", page: nil)
        } catch {
            state = .failed("Couldn't reach the update server.", page: nil)
        }
    }

    /// Downloads, checks and installs the version the last check found, then reopens Glance.
    func install() async {
        guard case .available(let update) = state else { return }
        state = .downloading(0)
        do {
            let installer = try UpdateInstaller(replacing: source.app)
            defer { installer.cleanUp() }
            for try await progress in source.download(update.archive, update.size, installer.archive) {
                state = .downloading(progress)
            }
            state = .installing
            let new = try await installer.unpack(update)
            guard !isScreenLocked() else { throw UpdateInstaller.Problem.locked }
            try installer.swap(in: new)
            source.relaunch(source.app)
        } catch let problem as UpdateInstaller.Problem {
            state = .failed(problem.message, page: update.page)
        } catch {
            state = .failed("The download didn't finish. Glance wasn't changed.", page: update.page)
        }
    }
}

/// What the updater needs from outside, so that checks can run it without a network.
struct UpdateSource {
    var feed: URL?
    var publicKey: Data?
    var version: String
    var bundleID: String
    var system: String
    var app: URL
    var fetch: (URL) async throws -> Data
    /// Address, expected size, destination. Yields progress from 0 to 1.
    var download: (URL, Int, URL) -> AsyncThrowingStream<Double, any Error>
    var relaunch: (URL) -> Void

    static var live: UpdateSource {
        func info(_ key: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return UpdateSource(
            // Both are set in Info.plist by whoever distributes the app.
            feed: info("GlanceUpdateFeed").flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
            publicKey: info("GlanceUpdateKey").flatMap { Data(base64Encoded: $0) },
            version: info("CFBundleShortVersionString") ?? "0",
            bundleID: Bundle.main.bundleIdentifier ?? "",
            system: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
            app: Bundle.main.bundleURL,
            fetch: { address in
                let session = URLSession(configuration: .anonymous)
                defer { session.finishTasksAndInvalidate() }
                let (data, response) = try await session.data(from: address)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                return data
            },
            download: Download.start,
            relaunch: { app in
                UpdateInstaller.reopen(app, after: ProcessInfo.processInfo.processIdentifier)
                NSApp.terminate(nil)
            }
        )
    }
}

extension URLSessionConfiguration {
    /// Says nothing about you or this Mac beyond what any connection reveals.
    nonisolated fileprivate static var anonymous: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        // The default values would reveal the macOS version and your languages.
        configuration.httpAdditionalHeaders = ["User-Agent": "Glance", "Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 20
        return configuration
    }
}

/// One file download with progress. Stops if the file turns out larger than announced.
nonisolated private final class Download: NSObject, URLSessionDownloadDelegate {
    private let size: Int64, destination: URL
    private let events: AsyncThrowingStream<Double, any Error>.Continuation

    private init(size: Int, destination: URL, events: AsyncThrowingStream<Double, any Error>.Continuation) {
        self.size = Int64(size)
        self.destination = destination
        self.events = events
    }

    static func start(_ address: URL, size: Int, to destination: URL) -> AsyncThrowingStream<Double, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { events in
            let session = URLSession(configuration: .anonymous, delegate: Download(size: size, destination: destination, events: events), delegateQueue: nil)
            events.onTermination = { _ in session.invalidateAndCancel() }
            session.downloadTask(with: address).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64, totalBytesWritten total: Int64, totalBytesExpectedToWrite: Int64) {
        if total > size { events.finish(throwing: URLError(.dataLengthExceedsMaximum)) } else { events.yield(Double(total) / Double(size)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            // The system deletes the file as soon as this returns.
            try FileManager.default.moveItem(at: location, to: destination)
        } catch { events.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        events.finish(throwing: error)
    }
}
