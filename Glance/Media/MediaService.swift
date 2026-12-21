import AppKit
import GlanceCore

/// A cover and the color that goes with it.
struct MediaCover: Equatable {
    var name: String
    var image: CGImage
    /// For the closed notch, where the whole picture would only cost memory and look rough.
    var small: CGImage
    var color: CGColor

    static func == (a: MediaCover, b: MediaCover) -> Bool { a.name == b.name }

    init(name: String, image: CGImage) {
        self.name = name
        self.image = image
        small = Self.shrunk(image) ?? image
        color = Self.accent(of: small)
    }

    private static func shrunk(_ image: CGImage) -> CGImage? {
        let side = 96
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        // Fills the square, as the notch does with covers that aren't one.
        let scale = CGFloat(side) / CGFloat(min(image.width, image.height)), width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        context.draw(image, in: CGRect(x: (CGFloat(side) - width) / 2, y: (CGFloat(side) - height) / 2, width: width, height: height))
        return context.makeImage()
    }

    /// The strongest color of a tiny copy, made light enough to read on black.
    private static func accent(of image: CGImage) -> CGColor {
        let side = 10
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .white }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var best = (score: -1.0, hue: 0.0, saturation: 0.0)
        for i in 0..<side * side {
            let c = (0..<3).map { Double(pixels[i * 4 + $0]) / 255 }, high = c.max() ?? 0, low = c.min() ?? 0
            let saturation = high > 0 ? (high - low) / high : 0, score = saturation * high
            guard score > best.score, high > low else { continue }
            let d = high - low
            let hue = high == c[0] ? ((c[1] - c[2]) / d).truncatingRemainder(dividingBy: 6) : high == c[1] ? (c[2] - c[0]) / d + 2 : (c[0] - c[1]) / d + 4
            best = (score, (hue < 0 ? hue + 6 : hue) / 6, saturation)
        }
        // A cover in black and white stays white.
        guard best.score > 0.12 else { return CGColor(gray: 1, alpha: 1) }
        return NSColor(hue: best.hue, saturation: min(best.saturation, 0.72), brightness: 0.98, alpha: 1).cgColor
    }
}

/// What is playing, where it comes from and what to do with it.
@Observable
final class MediaService {
    private(set) var current: MediaSource?
    private(set) var cover: MediaCover?
    private(set) var sources: [MediaSource] = []
    private(set) var state = MediaBridge.State.off

    /// Which way songs move: 1 forward, -1 back.
    private(set) var direction: CGFloat = 1
    @ObservationIgnored private var turning: Task<Void, Never>?

    @ObservationIgnored private let bridge: MediaBridge
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let notch: NotchController
    @ObservationIgnored private var picker = MediaPicker()
    @ObservationIgnored private var covers: [String: MediaCover] = [:]

    init(settings: SettingsStore, notch: NotchController, bridge: MediaBridge = MediaBridge()) {
        self.settings = settings
        self.notch = notch
        self.bridge = bridge
        bridge.onSources = { [weak self] in self?.received($0, active: $1) }
        bridge.onArtwork = { [weak self] in self?.received(MediaCover(name: $0, image: $1)) }
        bridge.onStateChange = { [weak self] in self?.state = $0 }
        notch.pages.media = self
    }

    /// After every change, for the players outside the notch.
    @ObservationIgnored var onPublish: (() -> Void)?
    /// Playing, or paused a short while ago.
    var isFresh: Bool { picker.isFresh(at: MonotonicClock.now()) }

    private var options: IslandPreferences.Media { settings.values.island.media }
    var wave: IslandPreferences.Media.Wave { options.wave }
    /// For the progress bar.
    var barColor: CGColor { options.bar == .white ? .white : cover?.color ?? .white }

    /// `wanted`: the island is on and has the notch.
    func update(wanted: Bool) {
        picker.defaultSource = options.defaultSource
        if wanted, options.isOn { bridge.start() } else {
            bridge.stop()
            picker = MediaPicker(defaultSource: options.defaultSource)
        }
        publish()
    }

    private func received(_ sources: [MediaSource], active: String?) {
        picker.update(sources, active: active, at: MonotonicClock.now())
        publish()
    }

    private func received(_ cover: MediaCover) {
        // A few songs back is enough for going to the previous one.
        if covers.count > 6 { covers = covers.filter { name, _ in picker.sources.contains { $0.artwork == name } } }
        covers[cover.name] = cover
        publish()
    }

    /// Also when the island opens, because a pause grows old without an event.
    func publish() {
        Wakeups.note("music")
        let source = picker.current, now = MonotonicClock.now()
        if sources != picker.sources { sources = picker.sources }
        let isNewSong = current?.title != source?.title || current?.id != source?.id
        if current != source { current = source }
        // A favorite belongs to one song.
        if isNewSong, option == .favorite { readOption() }
        // While a new cover is on its way, the old one of the same app stays.
        let found = source?.artwork.flatMap { covers[$0] }
        if source?.artwork == nil || found != nil { if cover != found { cover = found } }
        var glance = source.map(MediaGlance.init)
        glance?.artwork = cover?.name
        notch.update(media: glance, cover: cover, opensFirst: picker.isFresh(at: now))
        onPublish?()
    }

    // MARK: Commands

    func send(_ command: MediaCommand) {
        guard let current else { return }
        if command == .next || command == .previous {
            direction = command == .next ? 1 : -1
            // A song that ends by itself moves forward again.
            turning?.cancel()
            turning = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self?.direction = 1 }
            }
        }
        bridge.send(command, to: current.id)
    }

    func seek(to time: TimeInterval) {
        guard let current else { return }
        bridge.seek(to: time, in: current.id)
        // Until the app reports back, so the bar doesn't jump to where it was.
        self.current?.elapsed = time
        self.current?.timestamp = Date().timeIntervalSince1970
    }

    /// A swipe, an arrow key: the button answers as if it had been pressed.
    private(set) var nextPresses = 0
    private(set) var previousPresses = 0
    func skip(forward: Bool) {
        if forward { nextPresses += 1 } else { previousPresses += 1 }
        send(forward ? .next : .previous)
    }

    // MARK: The left button

    var option: PlayerOption { options.leftButton }

    /// How that works with the current app, if it does at all.
    private enum Route { case direct, step(MediaCommand), script(PlayerScript) }
    private var route: Route? {
        guard let current else { return nil }
        // Asked by name: an app that says nothing about its commands wouldn't do this either.
        func takes(_ command: MediaCommand) -> Bool { current.commands?.contains(command.rawValue) == true }
        switch option {
        case .shuffle: if takes(.setShuffle) { return .direct } else if takes(.toggleShuffle) { return .step(.toggleShuffle) }
        case .repeats: if takes(.setRepeat) { return .direct } else if takes(.toggleRepeat) { return .step(.toggleRepeat) }
        case .favorite: if takes(.like) { return .direct }
        }
        return PlayerScript(bundleID: current.bundleID, option: option).map(Route.script)
    }
    var hasOption: Bool { route != nil }

    /// From the app itself, or from its script.
    var optionState: PlayerOption.State {
        let told: PlayerOption.State? = switch option {
        case .shuffle: current?.shuffles.map { $0 ? .on : .off }
        case .repeats: current?.repeatMode.map { $0 == 3 ? .on : $0 == 2 ? .one : .off }
        case .favorite: current?.isLiked.map { $0 ? .on : .off }
        }
        return told ?? scripted ?? .off
    }
    private var scripted: PlayerOption.State?

    func pressOption() {
        guard let current, let route else { return }
        switch route {
        case .direct:
            switch option {
            case .shuffle: bridge.setShuffle(optionState == .off, in: current.id)
            case .repeats: bridge.setRepeat(PlayerOption.nextRepeat(after: current.repeatMode ?? 1), in: current.id)
            case .favorite:
                bridge.setLiked(optionState == .off, in: current.id)
                // Not every app reports back.
                if current.isLiked == nil { scripted = optionState == .off ? .on : .off }
            }
        case .step(let command): bridge.send(command, to: current.id)
        case .script(let script): Task { if let now = await script.press() { scripted = now } }
        }
    }

    /// Only if you have allowed it before. Opening the notch must never bring up a question.
    private func readOption() {
        guard case .script(let script)? = route else { return scripted = nil }
        Task { scripted = await script.state() }
    }

    /// The island is about to open.
    func prepare() {
        publish()
        readOption()
    }

    func openApp() {
        guard let id = current?.bundleID, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Sources

    struct Choice: Identifiable, Equatable {
        /// Bundle identifier, or `nil` for automatic.
        var id: String?
        var name: String
    }

    private static let players = [
        "com.spotify.client", "com.apple.Music", "com.apple.podcasts", "com.apple.TV", "com.tidal.desktop", "com.apple.Safari", "com.google.Chrome",
        "company.thebrowser.dia", "com.brave.Browser", "org.mozilla.firefox", "company.thebrowser.Browser", "com.microsoft.edgemac", "org.videolan.vlc",
    ]

    /// What has media now, common players that are installed, and the one already chosen.
    var choices: [Choice] {
        var seen = Set<String>(), result = [Choice(id: nil, name: "Automatic")]
        func add(_ id: String, _ name: String?) {
            guard !id.isEmpty, seen.insert(id).inserted else { return }
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            guard let title = name.flatMap({ $0.isEmpty ? nil : $0 }) ?? app.map({ FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }) else { return }
            result.append(Choice(id: id, name: title))
        }
        for source in sources { add(source.bundleID, source.name) }
        for id in Self.players { add(id, nil) }
        if let chosen = options.defaultSource { add(chosen, nil) }
        return result
    }

    /// Makes a source the default and shows it right away if it has something.
    func makeDefault(_ id: String?) {
        settings.values.island.media.defaultSource = id
        picker.defaultSource = id
        if let source = picker.sources.first(where: { $0.bundleID == id }) { picker.choose(source.id) }
        publish()
    }

    /// For the island's right-click menu. Lists only what has media now.
    func menu() -> NSMenu? {
        guard options.isOn, !sources.isEmpty else { return nil }
        let menu = NSMenu()
        for choice in choices where choice.id == nil || choice.id == options.defaultSource || sources.contains(where: { $0.bundleID == choice.id }) {
            let item = NSMenuItem.running(choice.name) { [weak self] in self?.makeDefault(choice.id) }
            item.state = choice.id == options.defaultSource ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}

extension NSMenuItem {
    private final class Runner: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    /// A menu item that runs a closure.
    static func running(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let runner = Runner(run), item = NSMenuItem(title: title, action: #selector(Runner.fire), keyEquivalent: "")
        item.target = runner
        // Menu items hold their target weakly.
        item.representedObject = runner
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }
}
