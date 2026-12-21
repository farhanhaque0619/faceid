// Shows the real island view in a window behind the desktop and captures that window,
// so pictures contain exactly what macOS composes: springs, blur, masks and SwiftUI.
// Touches no hardware and no settings. Run by scripts/island-shots.sh.
import AppKit
import GlanceCore
import SwiftUI

@main
enum IslandShots {
    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /// Only used on our own window, which needs no permission. Gone from the SDK, still in the system.
    private static let capture = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Capture.self) }
    private static let output = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
    private static var view: IslandView!
    private static var pageModel: IslandPagesModel?
    private static var window: NSWindow!

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run() } catch {
                print("Couldn't finish: \(error)")
                exit(1)
            }
            exit(0)
        }
        app.run()
    }

    private static func attach(_ anchor: IslandAnchor, _ preferences: IslandPreferences = .init()) async {
        window?.orderOut(nil)
        view = IslandView(frame: CGRect(origin: .zero, size: IslandView.size))
        view.anchor = anchor
        view.preferences = preferences
        let model = IslandPagesModel()
        model.battery = .init(percentage: 80, isPluggedIn: true, isCharging: true, minutesLeft: 48)
        model.devices = devices
        view.isDatePageCompact = devices.isEmpty
        model.levels = [.sound: LevelReading(kind: .sound, value: 0.45, symbol: "airpodspro"), .display: LevelReading(kind: .display, value: 0.8), .keyboard: LevelReading(kind: .keyboard, value: 0.3)]
        if let media = sampleMedia {
            model.media = media
            model.pages = IslandPage.allCases
            view.cover = media.cover
        }
        model.isMicrophoneMuted = false
        pageModel = model
        view.makePage = { page, metrics in AnyView(IslandPageView(page: page, model: model, metrics: metrics)) }
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: IslandView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Below the desktop picture: composed, but never seen.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.contentView = view
        if let screen = NSScreen.main { panel.setFrameOrigin(CGPoint(x: screen.frame.midX - 320, y: screen.frame.midY)) }
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        window = panel
        await nap(0.12)
    }

    private static let phone = DeviceBattery(phone: "", model: "iPhone17,1", percentage: 50, isRough: true)!
    private static let accessories = [
        DeviceBattery(id: "a", name: "AirPods", kind: .headphones, symbol: "airpodspro", percentage: 100, isCharging: true),
        DeviceBattery(id: "c", name: "Case", kind: .chargingCase, symbol: "airpodspro.chargingcase.wireless", percentage: 77),
        DeviceBattery(id: "t", name: "Trackpad", kind: .trackpad, symbol: "rectangle.and.hand.point.up.left.fill", percentage: 18),
    ]
    private static var devices = [phone] + accessories

    /// Headphones connecting, as it happens.
    private static func models(_ notch: IslandAnchor) async throws {
        DeviceModels.folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Glance/Resources/Headphones")
        var film: [CGImage?] = []
        for (model, level) in [(IslandNotice.Model.airPodsPro, 85), (.airPods, 45), (.airPodsMax, 15), (.beatsStudio, 72)] {
            await DeviceModels.prepare(model)
            await attach(notch)
            view.show(.idle)
            await nap(0.3)
            view.show(.notice(IslandNotice(kind: .connection, model: model, title: "x", detail: "\(level)%", symbol: "airpodspro", tint: .battery(level))))
            for pause in [0.12, 0.2, 0.3, 2.6] {
                await nap(pause)
                film.append(shot())
            }
        }
        DeviceModels.forget()
        try sheet(film, columns: 4, "models.png", anchor: notch, scale: 2, crop: CGSize(width: 410, height: 60))
    }

    /// The two players outside the notch, with a made-up cover.
    private static func players() async throws {
        guard let defaults = UserDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: "glance-shots-\(UUID().uuidString)").path) else { return }
        let settings = SettingsStore(defaults: defaults), media = MediaService(settings: settings, notch: NotchController(settings: settings), bridge: bridge)
        sampleMedia = media
        func present(_ view: some View, _ size: CGSize) async {
            window?.orderOut(nil)
            let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            panel.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            if let screen = NSScreen.main { panel.setFrameOrigin(CGPoint(x: screen.frame.minX, y: screen.frame.minY)) }
            panel.orderFrontRegardless()
            window = panel
            await nap(0.3)
        }
        func save(_ name: String) throws { if let image = shot() { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: output.appending(path: name)) } }

        for (name, picture, title, artist) in [("colors", painting([0.93, 0.05, 0.12, 0.6]), "First Light", "The Placeholders"), ("pale", painting([], pale: true), "A Rather Long Title That Will Not Fit on One Line at This Size", "Someone & the Others")] {
            _ = play(title, artist, hue: 0.55, picture: picture, cover: name)
            let state = FullScreenPlayer.State()
            await present(FullScreenPlayerView(media: media, state: state), CGSize(width: 1440, height: 900))
            state.isShown = true
            for i in 0..<4 where name == "colors" {
                await nap(0.07)
                try save("full-opening-\(i).png")
            }
            await nap(1.4)
            try save("full-\(name).png")
            state.isIdle = true
            await nap(1.4)
            try save("full-\(name)-idle.png")
            await present(LockScreenCard(media: media).frame(width: LockScreenPlayer.card.width, height: LockScreenPlayer.card.height).padding(LockScreenPlayer.margin), CGSize(width: 412, height: 208))
            await nap(0.6)
            try save("lock-\(name).png")
        }
        sampleMedia = nil
    }

    /// Soft shapes in several colors, or almost white.
    private static func painting(_ hues: [CGFloat], pale: Bool = false) -> CGImage? {
        guard let context = CGContext(data: nil, width: 640, height: 640, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(pale ? CGColor(red: 0.93, green: 0.95, blue: 0.94, alpha: 1) : CGColor(red: 0.13, green: 0.09, blue: 0.24, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 640))
        for (i, hue) in (pale ? [0.6, 0.62, 0.58] : hues).enumerated() {
            context.setFillColor(NSColor(hue: hue, saturation: pale ? 0.3 : 0.85, brightness: pale ? 0.6 : 0.95, alpha: 0.9).cgColor)
            let size = CGFloat(330 - i * 50)
            context.fillEllipse(in: CGRect(x: [40, 330, 150, 380][i], y: [280, 330, 60, 40][i], width: Int(size), height: Int(size)))
        }
        return context.makeImage()
    }

    /// Pages up close, at full resolution, on the notch of this Mac and on others.
    private static func closeUps(_ notch: IslandAnchor) async throws {
        guard let defaults = UserDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: "glance-shots-\(UUID().uuidString)").path) else { return }
        let settings = SettingsStore(defaults: defaults)
        sampleMedia = MediaService(settings: settings, notch: NotchController(settings: settings), bridge: bridge)
        let song = play("Sonnentanz - Sun Don't Shine", "Klangkarussell", hue: 0.55)
        var images: [CGImage?] = []
        for (anchor, some) in [(notch, [phone] + accessories), (IslandAnchor(size: CGSize(width: 185, height: 32), hasNotch: true), [phone, accessories[0]]), (.pill, [])] {
            devices = some
            await attach(anchor)
            for scene in [IslandScene.media(song), .page(.nowPlaying), .page(.overview), .page(.controls)] {
                view.show(scene)
                await nap(0.9)
                images.append(shot())
            }
            let service = TimerService(settings: settings, notch: NotchController(settings: settings)), timer = CountdownTimer(minutes: 25, at: Date().addingTimeInterval(-600))
            pageModel?.timer = service
            pageModel?.isKeptAwake = true
            pageModel?.isMicrophoneMuted = true
            for extras in [IslandExtras(isMuted: true), IslandExtras(timer: timer, isMuted: true)] {
                view.show(.status(extras))
                await nap(0.9)
                images.append(shot())
            }
            view.show(.media(song, IslandExtras(isMuted: true)))
            await nap(0.9)
            images.append(shot())
            view.show(.media(song, IslandExtras(timer: timer, isMuted: true)))
            await nap(0.9)
            images.append(shot())
            view.show(.status(IslandExtras(timer: timer)))
            await nap(0.9)
            images.append(shot())
            view.show(.media(song, IslandExtras(timer: timer)))
            await nap(0.9)
            images.append(shot())
            for isRunning in [false, true] {
                settings.values.timer = isRunning ? timer : nil
                view.show(.page(isRunning ? .controls : .overview))
                view.show(.page(.timer))
                await nap(0.9)
                images.append(shot())
            }
            var focus = CountdownTimer(focus: FocusPlan(), at: Date().addingTimeInterval(-300))
            settings.values.island.showsFocusTimer = true
            for step in 0..<3 {
                settings.values.timer = step == 0 ? nil : focus
                if step == 1 { focus.next(at: Date().addingTimeInterval(-60)) }
                view.show(.page(.overview))
                view.show(.page(.timer))
                await nap(0.9)
                images.append(shot())
            }
            settings.values.timer = nil
            view.show(.status(IslandExtras(timer: focus)))
            await nap(0.9)
            images.append(shot())
        }
        try sheet(images, columns: 4, "close.png", anchor: notch, scale: 2, crop: CGSize(width: 410, height: 200))
        devices = [phone] + accessories
        sampleMedia = nil
    }

    /// Two songs, as if the helper had sent them.
    private static var sampleMedia: MediaService?
    private static var bridge = MediaBridge(library: nil)

    private static func cover(_ hue: CGFloat) -> CGImage? {
        let context = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let context, let gradient = CGGradient(colorsSpace: nil, colors: [NSColor(hue: hue, saturation: 0.85, brightness: 1, alpha: 1).cgColor, NSColor(hue: hue + 0.14, saturation: 0.9, brightness: 0.35, alpha: 1).cgColor] as CFArray, locations: nil) else { return nil }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 300, y: 300), options: [])
        context.setFillColor(CGColor(gray: 1, alpha: 0.85))
        context.fillEllipse(in: CGRect(x: 95, y: 95, width: 110, height: 110))
        return context.makeImage()
    }

    private static func play(_ title: String, _ artist: String, hue: CGFloat, playing: Bool = true, picture: CGImage? = nil, cover name: String? = nil) -> MediaGlance {
        let name = name ?? "cover \(hue)"
        var source = MediaSource(
            id: "sample:1", bundleID: "com.apple.Music", name: "Music", isPlaying: playing, title: title, artist: artist, duration: 216, elapsed: 61,
            timestamp: Date().timeIntervalSince1970, artwork: name
        )
        source.isExplicit = title.count > 20
        if let picture = picture ?? cover(hue) { bridge.onArtwork?(name, picture) }
        bridge.onSources?([source], nil)
        var glance = MediaGlance(source)
        glance.artwork = name
        view?.cover = sampleMedia?.cover
        return glance
    }

    private static func mediaShots(_ notch: IslandAnchor) async throws {
        guard let defaults = UserDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: "glance-shots-\(UUID().uuidString)").path) else { return }
        let settings = SettingsStore(defaults: defaults)
        sampleMedia = MediaService(settings: settings, notch: NotchController(settings: settings), bridge: bridge)
        var images: [CGImage?] = []
        for anchor in [notch, .pill] {
            var song = play("First Light", "The Placeholders", hue: 0.55)
            await attach(anchor)
            for scene in [IslandScene.peek(song), .media(song)] {
                view.show(scene)
                await nap(1)
                images.append(shot())
            }
            song = play("First Light", "The Placeholders", hue: 0.55, playing: false)
            view.show(.media(song))
            await nap(1)
            images.append(shot())
            song = play("A Rather Long Title That Will Not Fit Beside Any Notch", "Someone & the Others", hue: 0.02)
            for scene in [IslandScene.peek(song), .page(.nowPlaying)] {
                view.show(scene)
                await nap(1)
                images.append(shot())
            }
            _ = play("First Light", "The Placeholders", hue: 0.55, playing: false)
            await nap(0.6)
            images.append(shot())
        }
        try sheet(images, columns: 3, "media.png", anchor: notch)

        // Opening from the song, as it happens, and one song turning into the next.
        var film: [CGImage?] = []
        func roll(_ count: Int) async {
            for _ in 0..<count {
                film.append(shot())
                await nap(0.03)
            }
        }
        var song = play("First Light", "The Placeholders", hue: 0.55)
        await attach(notch)
        view.show(.media(song))
        await nap(0.8)
        view.show(.page(.nowPlaying))
        await roll(9)
        await nap(0.5)
        view.show(.media(song))
        await roll(6)
        song = play("Another One", "Trio", hue: 0.3)
        view.show(.peek(song))
        await roll(9)
        try sheet(film, columns: 3, "media-film.png", anchor: notch)
        sampleMedia = nil
    }

    private static func nap(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Pixels: how far the black shape is from the middle. Layers: the same, asked directly.
    private static func offCenter(_ image: CGImage) -> CGFloat? {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let scale = CGFloat(image.width) / IslandView.size.width, y = Int(20 * scale), xs = (0..<image.width).filter { bytes[y * image.bytesPerRow + $0 * 4 + 3] > 200 }
        guard let first = xs.first, let last = xs.last else { return nil }
        return (CGFloat(first + last) / 2 / scale - IslandView.size.width / 2).rounded()
    }
    private static func layerCenter(_ layer: CALayer) -> String {
        var found: [String] = []
        func visit(_ l: CALayer, _ depth: Int) {
            let shown = l.presentation() ?? l
            if abs(shown.position.x - l.position.x) > 1 || !(l.animationKeys() ?? []).filter({ $0.contains("position") || $0.contains("transform") }).isEmpty { found.append("\(type(of: l)) at \(Int(l.position.x)) shown \(Int(shown.position.x)) keys \(l.animationKeys() ?? [])") }
            if depth < 5 { for one in l.sublayers ?? [] { visit(one, depth + 1) } }
        }
        visit(layer, 0)
        return found.prefix(4).joined(separator: "; ")
    }
    private static func shot() -> CGImage? {
        let first = rawShot()
        guard let first, first.width == Int(IslandView.size.width * 2), let off = offCenter(first), abs(off) > 3 else { return first }
        let frame = window.frame, layers = view.layer.map(layerCenter) ?? ""
        let again = rawShot(), then = again.flatMap(offCenter) ?? 0
        // The window server sometimes hands back an older frame. The layers say whether it was one.
        if !layers.isEmpty || abs(then) > 3 { print("Off center by \(Int(off)) points, then \(Int(then)), window at \(Int(frame.minX)): \(layers)") }
        return again
    }
    private static func rawShot() -> CGImage? {
        CATransaction.flush()
        // Only this window, without its frame or shadow, at full resolution.
        guard let live = capture?(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue(),
              let copy = CGContext(
                  data: nil, width: live.width, height: live.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        // The picture keeps following the window until it is drawn somewhere.
        copy.draw(live, in: CGRect(x: 0, y: 0, width: live.width, height: live.height))
        return copy.makeImage()
    }

    private static func sheet(_ images: [CGImage?], columns: Int, _ name: String, anchor: IslandAnchor, scale: CGFloat = 1, crop: CGSize? = nil) throws {
        let whole = IslandView.size, size = CGSize(width: whole.width * scale, height: whole.height * scale), rows = (images.count + columns - 1) / columns
        let cell = crop.map { CGSize(width: $0.width * scale, height: $0.height * scale) } ?? CGSize(width: size.width - 130, height: size.height - 60)
        guard let context = CGContext(
            data: nil, width: Int(cell.width) * columns, height: Int(cell.height) * rows, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.interpolationQuality = .high
        for (i, image) in images.enumerated() {
            let box = CGRect(x: CGFloat(i % columns) * cell.width, y: CGFloat(rows - 1 - i / columns) * cell.height, width: cell.width - 3, height: cell.height - 3)
            context.saveGState()
            context.clip(to: box)
            let colors = [CGColor(red: 0.30, green: 0.42, blue: 0.62, alpha: 1), CGColor(red: 0.80, green: 0.64, blue: 0.68, alpha: 1)] as CFArray
            if let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: nil) {
                context.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: box.minY), end: CGPoint(x: box.minX, y: box.maxY), options: [])
            }
            if let image { context.draw(image, in: CGRect(x: box.midX - size.width / 2, y: box.maxY - size.height, width: size.width, height: size.height)) }
            context.restoreGState()
        }
        guard let picture = context.makeImage() else { return }
        try NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])?.write(to: output.appending(path: name))
    }

    private static func run() async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let notch = IslandAnchor(size: CGSize(width: 220, height: 38), hasNotch: true)
        if CommandLine.arguments.contains("players") { return try await players() }
        if CommandLine.arguments.contains("models") { return try await models(notch) }
        try await closeUps(notch)
        if CommandLine.arguments.contains("close") { return }
        try await players()
        let charging = IslandNotice(kind: .battery, title: "Charging", detail: "80%", symbol: "battery.100percent.bolt", tint: .green)
        let low = IslandNotice(kind: .battery, title: "Low Battery", detail: "20%", symbol: "battery.25percent", tint: .red)

        for (anchor, name) in [(notch, "states-notch.png"), (.pill, "states-pill.png")] {
            var images: [CGImage?] = []
            var plain = IslandPreferences(), full = IslandPreferences()
            full.sound.style = .decibel
            full.sound.showsPercentage = true
            full.display.style = .glow
            full.display.hidesLabel = true
            full.showsOutline = true
            plain.sound.showsPercentage = false
            for preferences in [plain, full] {
                await attach(anchor, preferences)
                for scene in [
                    IslandScene.idle, .level(LevelReading(kind: .sound, value: 0.6, symbol: "airpodspro")), .level(LevelReading(kind: .sound, value: 0.6, isMuted: true)),
                    .level(LevelReading(kind: .display, value: 0.8)), .level(LevelReading(kind: .keyboard, value: 0.2)),
                    .notice(preferences.showsOutline ? low : charging), .page(.overview), .page(.controls), .scan(.looking),
                ] {
                    view.show(scene)
                    await nap(1)
                    images.append(shot())
                }
            }
            try sheet(images, columns: 3, name, anchor: anchor)
        }

        // Opening, then turning a page, then closing, as it happens.
        await attach(notch)
        view.show(.idle)
        await nap(0.5)
        var film: [CGImage?] = []
        func roll(_ count: Int) async {
            for _ in 0..<count {
                film.append(shot())
                await nap(0.03)
            }
        }
        view.show(.page(.overview))
        await roll(9)
        await nap(0.5)
        view.show(.page(.controls))
        await roll(6)
        await nap(0.5)
        view.show(.idle)
        await roll(6)
        // The stretch at full volume.
        view.show(.level(LevelReading(kind: .sound, value: 1)))
        await nap(0.8)
        var overshoot = Overshoot()
        for i in 0..<3 { view.kick(by: overshoot.press(direction: 1, at: Double(i) * 0.03)) }
        await roll(6)
        try sheet(film, columns: 3, "film.png", anchor: notch)

        try await mediaShots(notch)
        try await measure(notch)
    }

    /// Width and height of the opaque shape over time.
    private static func measure(_ notch: IslandAnchor) async throws {
        func extent() -> CGSize {
            guard let image = shot(), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return .zero }
            let scale = CGFloat(image.width) / IslandView.size.width, row = image.bytesPerRow, middle = image.width / 2
            // Alpha is the last byte of each pixel in the window server's format.
            let y = Int(20 * scale), width = (0..<image.width).count { bytes[y * row + $0 * 4 + 3] > 127 }
            let height = (0..<image.height).count { bytes[$0 * row + middle * 4 + 3] > 127 }
            return CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        }
        await attach(notch)
        view.show(.idle)
        await nap(0.6)
        let closed = extent()
        view.show(.page(.overview))
        let start = CACurrentMediaTime()
        var samples: [(Double, CGSize)] = []
        while CACurrentMediaTime() - start < 1.2 {
            samples.append((CACurrentMediaTime() - start, extent()))
            await nap(0.004)
        }
        let settled = samples.last?.1 ?? .zero, peak = samples.max { $0.1.height < $1.1.height } ?? (0, .zero)
        print(String(format: "closed %.0f x %.0f, opened %.0f x %.0f", closed.width, closed.height, settled.width, settled.height))
        print(String(format: "peak %.0f x %.0f at %.2f s: %.1f%% past the end in height", peak.1.width, peak.1.height, peak.0, 100 * (peak.1.height - settled.height) / (settled.height - closed.height)))
        print("samples: \(samples.count)")
    }
}
