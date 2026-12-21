// A pretend music app for trying out Now Playing: silent, with made-up songs. It writes
// every command it receives to a file. Built and started by scripts/media-check.sh.
import AppKit
import AVFoundation
import MediaPlayer

@main
enum StandInPlayer {
    private static let engine = AVAudioEngine(), node = AVAudioPlayerNode()
    private static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Player"
    private static let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    private static var songs = [("First Light", "The Placeholders", 201.0), ("A Rather Long Title That Will Not Fit Beside Any Notch", "Someone & the Others", 185.0), ("Short", "Trio", 64.0)]
    private static var index = 0, elapsed = 0.0, since = Date(), isPlaying = false, shuffles = false, isSlow = false

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let silence = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!, frameCapacity: 44100)!
        silence.frameLength = 44100
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: silence.format)
        // Silence at no volume, so nothing is ever heard.
        engine.mainMixerNode.outputVolume = 0
        node.scheduleBuffer(silence, at: nil, options: .loops)

        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ title: String, _ action: @escaping (MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            command.addTarget { event in
                MainActor.assumeIsolated {
                    note(title)
                    if isSlow { Thread.sleep(forTimeInterval: 0.6) }
                    action(event)
                    publish()
                }
                return .success
            }
        }
        on(center.playCommand, "play") { _ in play(true) }
        on(center.pauseCommand, "pause") { _ in play(false) }
        on(center.togglePlayPauseCommand, "toggle") { _ in play(!isPlaying) }
        on(center.nextTrackCommand, "next") { _ in go(1) }
        on(center.previousTrackCommand, "previous") { _ in go(-1) }
        on(center.changeShuffleModeCommand, "shuffle") { _ in shuffles.toggle() }
        on(center.changeRepeatModeCommand, "repeat") { note("repeat \(($0 as? MPChangeRepeatModeCommandEvent)?.repeatType.rawValue ?? -1)") }
        on(center.likeCommand, "like") { _ in }
        on(center.changePlaybackPositionCommand, "seek") { event in
            elapsed = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            since = Date()
            note(String(format: "seek to %.0f", elapsed))
        }
        // "play", "pause" or "next" from the test script.
        DistributedNotificationCenter.default().addObserver(forName: .init("dev.glance.standin.\(name)"), object: nil, queue: .main) { message in
            let order = message.userInfo?["order"] as? String
            MainActor.assumeIsolated {
                switch order {
                case "play": play(true)
                case "pause": play(false)
                case "next": go(1)
                case "slow": isSlow = true
                case "quick": isSlow = false
                case "quit": exit(0)
                default: break
                }
                publish()
            }
        }
        if CommandLine.arguments.contains("playing") { play(true) }
        publish()
        note("ready")
        NSApplication.shared.run()
    }

    private static func note(_ text: String) {
        let file = folder.appending(path: "\(name).log"), old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (old + text + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private static var position: Double { elapsed + (isPlaying ? Date().timeIntervalSince(since) : 0) }

    private static func play(_ on: Bool) {
        elapsed = position
        since = Date()
        isPlaying = on
        if on {
            try? engine.start()
            node.play()
        } else {
            node.pause()
            engine.pause()
        }
    }

    private static func go(_ step: Int) {
        index = (index + step + songs.count) % songs.count
        elapsed = 0
        since = Date()
    }

    /// Drawn right away, because macOS reads it on a thread of its own.
    private static func cover(_ hue: CGFloat) -> NSImage {
        let box = CGRect(x: 0, y: 0, width: 300, height: 300)
        guard let context = CGContext(
            data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSGradient(starting: NSColor(hue: hue, saturation: 0.8, brightness: 0.95, alpha: 1), ending: NSColor(hue: hue + 0.12, saturation: 0.9, brightness: 0.4, alpha: 1))?.draw(in: box, angle: -60)
        NSGraphicsContext.current = nil
        return context.makeImage().map { NSImage(cgImage: $0, size: box.size) } ?? NSImage()
    }

    nonisolated private static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private static func publish() {
        let song = songs[index], center = MPNowPlayingInfoCenter.default(), hue = CGFloat(index) / 3 + (name.hasSuffix("B") ? 0.15 : 0)
        let art = cover(hue)
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: song.0, MPMediaItemPropertyArtist: "\(song.1)", MPMediaItemPropertyAlbumTitle: "Album of \(name)",
            MPMediaItemPropertyPlaybackDuration: song.2, MPNowPlayingInfoPropertyElapsedPlaybackTime: position, MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPMediaItemPropertyArtwork: artwork(art), MPMediaItemPropertyIsExplicit: index == 1,
        ]
        center.playbackState = isPlaying ? .playing : .paused
        MPRemoteCommandCenter.shared().changeShuffleModeCommand.currentShuffleType = shuffles ? .items : .off
    }
}
