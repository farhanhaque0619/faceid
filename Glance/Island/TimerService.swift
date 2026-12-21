import AppKit
import GlanceCore

/// The countdown: sets it, wakes up once when it ends, and rings.
@Observable
final class TimerService {
    var current: CountdownTimer? { settings.values.timer }
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let notch: NotchController
    @ObservationIgnored private var alarm: (any DispatchSourceTimer)?
    @ObservationIgnored private var ringing: Task<Void, Never>?
    private static let ringTime = 40.0, pause = 1.7

    init(settings: SettingsStore, notch: NotchController) {
        self.settings = settings
        self.notch = notch
    }

    /// Once at launch: goes on with a timer from before.
    func restore() {
        if let timer = current, timer.isFinished || timer.end.map({ Date().timeIntervalSince($0) > CountdownTimer.grace }) ?? false { settings.values.timer = nil }
        update()
    }

    func start(minutes: Int) { set(CountdownTimer(minutes: minutes, at: Date())) }
    func toggle() { change { $0.toggle(at: Date()) } }
    func add(minutes: Int) { change { $0.add(minutes: minutes, at: Date()) } }
    func cancel() { set(nil) }

    /// Someone noticed. Swiped away, it is over; otherwise the page offers to start it again.
    func acknowledge(isDismissed: Bool) {
        guard current?.isFinished == true else { return }
        if isDismissed { cancel() } else { hush() }
    }

    private func change(_ action: (inout CountdownTimer) -> Void) {
        guard var timer = current else { return }
        action(&timer)
        set(timer)
    }

    private func set(_ timer: CountdownTimer?) {
        settings.values.timer = timer
        hush()
        update()
    }

    private func hush() {
        ringing?.cancel()
        ringing = nil
    }

    private func update() {
        alarm?.cancel()
        alarm = nil
        notch.update(timer: current)
        guard let end = current?.end else { return }
        // By the wall clock, so that time asleep counts too.
        let new = DispatchSource.makeTimerSource(queue: .main)
        new.schedule(wallDeadline: .now() + max(0, end.timeIntervalSinceNow), leeway: .milliseconds(50))
        new.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        new.activate()
        alarm = new
    }

    private func finish() {
        guard var timer = current else { return }
        guard timer.advance(to: Date()) else { return update() }
        settings.values.timer = timer
        update()
        ringing = Task { [weak self] in
            let end = Date().addingTimeInterval(Self.ringTime)
            while !Task.isCancelled, Date() < end {
                NSSound(named: "Glass")?.play()
                try? await Task.sleep(for: .seconds(Self.pause))
            }
            // The notch goes on showing it for a while, silently.
            try? await Task.sleep(for: .seconds(CountdownTimer.grace - Self.ringTime))
            if !Task.isCancelled, let self, current?.isFinished == true { cancel() }
        }
    }
}
