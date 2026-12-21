import CoreGraphics
import Foundation
import GlanceCore
import ImageIO
import os

/// Runs the media helper and talks to it.
///
/// Since macOS 15.4 only processes of macOS itself may ask what is playing. So the helper
/// library, MediaHelper/MediaHelper.m, is loaded by the Perl that comes with macOS.
/// It needs no permission and sends nothing off the Mac. If a macOS update stops this, or Perl is
/// gone, Now Playing is unavailable and nothing else changes.
final class MediaBridge {
    enum State: Equatable { case off, running, unavailable }

    var onSources: (([MediaSource], _ active: String?) -> Void)?
    var onArtwork: ((_ name: String, CGImage) -> Void)?
    var onStateChange: ((State) -> Void)?
    private(set) var state = State.off { didSet { if state != oldValue { onStateChange?(state) } } }

    private let library: URL?
    private let defaults: UserDefaults
    private var process: Process?
    private var input: FileHandle?
    private var retries: [Duration] = []
    private var retry: Task<Void, Never>?
    /// Set while the helper makes another app the active one for a command. If the helper was
    /// killed right then, the next one undoes it.
    private static let overrideKey = "mediaOverride"

    private static let script = """
    require DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or exit 79; \
    my $f = DynaLoader::dl_find_symbol($l, 'glance_media') or exit 78; DynaLoader::dl_install_xsub('main::run', $f); main::run();
    """

    init(library: URL? = Bundle.main.privateFrameworksURL?.appending(path: "libGlanceMedia.dylib"), defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
    }

    func start() {
        guard process == nil, state != .running else { return }
        retries = [.seconds(2), .seconds(30)]
        launch()
    }

    func stop() {
        retry?.cancel()
        // The helper ends by itself when this closes, after putting everything back.
        try? input?.close()
        input = nil
        process = nil
        state = .off
    }

    func send(_ command: MediaCommand, to source: String) { write(["command": command.rawValue, "source": source]) }
    func setShuffle(_ on: Bool, in source: String) { write(["shuffle": on, "source": source]) }
    func setRepeat(_ mode: Int, in source: String) { write(["repeat": mode, "source": source]) }
    func setLiked(_ on: Bool, in source: String) { write(["like": on, "source": source]) }
    func seek(to time: TimeInterval, in source: String) { write(["seek": time, "source": source]) }

    private func write(_ message: [String: Any]) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        try? input.write(contentsOf: data)
    }

    private func launch() {
        guard let library, FileManager.default.fileExists(atPath: library.path) else { return state = .unavailable }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = ["-e", Self.script, library.path]
        // Nothing from outside may change what Perl loads.
        process.environment = defaults.string(forKey: Self.overrideKey).map { ["GLANCE_RECOVER": $0] } ?? [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to a helper that has just ended must be an error, not the end of Glance.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let lines = Lines { [weak self, weak process] message in
            Task { @MainActor in if let self, let process, self.process === process { self.receive(message) } }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { lines.add(data) }
        }
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            Task { @MainActor in self?.ended(ended, status: status) }
        }
        do { try process.run() } catch { return state = .unavailable }
        self.process = process
        self.input = input.fileHandleForWriting
        state = .running
    }

    private func ended(_ ended: Process, status: Int32) {
        // Stopped on purpose, or replaced already.
        guard ended === process else { return }
        process = nil
        input = nil
        onSources?([], nil)
        Log.app.error("media helper ended with status \(status)")
        // 78 and 79 mean that macOS no longer offers what it needs.
        guard status != 78, status != 79, !retries.isEmpty else { return state = .unavailable }
        let wait = retries.removeFirst()
        state = .off
        retry = Task { [weak self] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { self?.launch() }
        }
    }

    private func receive(_ message: Message) {
        switch message {
        case .sources(let sources, let active): onSources?(sources, active)
        case .artwork(let name, let image): onArtwork?(name, image)
        case .override(let bundle): if bundle.isEmpty { defaults.removeObject(forKey: Self.overrideKey) } else { defaults.set(bundle, forKey: Self.overrideKey) }
        }
    }

    nonisolated private enum Message: @unchecked Sendable {
        case sources([MediaSource], active: String?)
        case artwork(String, CGImage)
        case override(String)
    }

    /// Puts the output back together into lines and reads them, away from the main thread.
    nonisolated private final class Lines: Sendable {
        private let buffer = OSAllocatedUnfairLock(initialState: Data())
        private let onMessage: @Sendable (Message) -> Void
        /// Far more than a cover needs.
        private static let limit = 4_000_000

        init(_ onMessage: @escaping @Sendable (Message) -> Void) { self.onMessage = onMessage }

        func add(_ data: Data) {
            let lines = buffer.withLock { buffer -> [Data] in
                buffer.append(data)
                guard let last = buffer.lastIndex(of: 0x0A) else {
                    if buffer.count > Self.limit { buffer = Data() }
                    return []
                }
                let complete = buffer[..<last]
                buffer = Data(buffer[(last + 1)...])
                return complete.split(separator: 0x0A).map { Data($0) }
            }
            for line in lines { if let message = Self.read(line) { onMessage(message) } }
        }

        private struct Raw: Decodable {
            /// One source that can't be read doesn't cost the others.
            struct Lenient: Decodable {
                let source: MediaSource?
                init(from decoder: any Decoder) throws { source = try? MediaSource(from: decoder) }
            }
            var sources: [Lenient]?
            var active: String?
            var artwork: String?
            var data: Data?
            var override: String?
        }

        private static func read(_ line: Data) -> Message? {
            guard let raw = try? JSONDecoder().decode(Raw.self, from: line) else { return nil }
            if let sources = raw.sources { return .sources(sources.compactMap(\.source), active: raw.active) }
            if let name = raw.artwork, let data = raw.data, let file = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(file, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) { return .artwork(name, image) }
            return raw.override.map(Message.override)
        }
    }
}
