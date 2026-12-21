import AppKit
import GlanceCore
import IOKit.pwr_mgt

/// Opens the full-screen player as a screen saver: while music plays and nobody has
/// touched the Mac for a while.
///
/// It stays away while another app keeps the display on, as for a film, a call or a
/// presentation, and while a full-screen app is in front. Off, or without music, nothing
/// runs. Otherwise it wakes up once at the time it would be due.
final class PlayerSaver {
    private let media: MediaService
    private let player: FullScreenPlayer
    private let settings: SettingsStore
    private let isBusy: () -> Bool
    private var next: Timer?
    private var isRunning = false, isLocked = false, isDisplayAwake = true
    private var tokens: [any NSObjectProtocol] = []

    init(media: MediaService, player: FullScreenPlayer, settings: SettingsStore, isBusy: @escaping () -> Bool) {
        self.media = media
        self.player = player
        self.settings = settings
        self.isBusy = isBusy
        for (name, isAwake) in [(NSWorkspace.screensDidSleepNotification, false), (NSWorkspace.screensDidWakeNotification, true)] {
            tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isDisplayAwake = isAwake
                    if !isAwake, self?.player.state.isSaver == true { self?.player.close(animated: false) }
                    self?.update()
                }
            })
        }
    }

    func update(isRunning: Bool? = nil, isLocked: Bool? = nil) {
        if let isRunning { self.isRunning = isRunning }
        if let isLocked { self.isLocked = isLocked }
        let options = settings.values.island.media
        guard self.isRunning, options.isOn, options.opensWhenIdle, media.current?.isPlaying == true, !self.isLocked, isDisplayAwake, !player.isOpen else {
            next?.invalidate()
            next = nil
            return
        }
        if next == nil { look(after: SaverRule.wait(idle: Self.idleTime(), after: limit)) }
    }

    private var limit: TimeInterval { TimeInterval(settings.values.island.media.idleMinutes * 60) }

    private func look(after time: TimeInterval) {
        next?.invalidate()
        let new = Timer(timeInterval: time, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        new.tolerance = min(time * 0.1, 5)
        RunLoop.main.add(new, forMode: .common)
        next = new
    }

    private func look() {
        next = nil
        let idle = Self.idleTime(), screen = NSScreen.main ?? NSScreen.screens.first
        let isFullScreen = screen?.displayID.map { FullScreen.displays().contains($0) } ?? false
        if SaverRule.mayOpen(idle: idle, after: limit, isPlaying: media.current?.isPlaying == true, isLocked: isLocked, isDisplayHeld: Self.isDisplayHeld(), isFullScreen: isFullScreen, isBusy: isBusy()) {
            player.open(on: screen, asSaver: true, keepsDisplayOn: settings.values.island.media.keepsDisplayOn)
        } else if idle < limit {
            look(after: SaverRule.wait(idle: idle, after: limit))
        } else {
            // Something is in the way. That may end without anyone touching the Mac.
            look(after: 60)
        }
    }

    /// Since the last key, click, or movement. Says how long ago, and nothing about what.
    static func idleTime() -> TimeInterval { CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0 }

    /// Does another app keep the display on?
    static func isDisplayHeld() -> Bool {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let list = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        let types: Set = [kIOPMAssertPreventUserIdleDisplaySleep as String, kIOPMAssertionTypeNoDisplaySleep as String]
        return list.contains { process, held in process.int32Value != getpid() && held.contains { types.contains($0["AssertType"] as? String ?? "") && ($0["AssertLevel"] as? Int ?? 0) != 0 } }
    }
}
