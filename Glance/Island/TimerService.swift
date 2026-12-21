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
    func startFocus() { set(CountdownTimer(focus: settings.values.island.focusPlan, at: Date())) }
    /// To the break, or back to work.
    func skip() { change { $0.next(at: Date()) } }
    func toggle() { change { $0.toggle(at: Date()) } }
    func add(minutes: Int) { change { $0.add(minutes: minutes, at: Date()) } }
    func cancel() { set(nil) }

    /// Someone noticed. Swiped away, it is over; otherwise the page offers to start it again.
    func acknowledge(isDismissed: Bool) {
        guard current?.isFinished == true else { return }
        if isDismissed { cancel() } else { hush() }
    }

    var plan: FocusPlan {
        get { settings.values.island.focusPlan }
        set { settings.values.island.focusPlan = newValue }
    }
    /// Which half of the page was used last.
    var showsFocus: Bool {
        get { settings.values.island.showsFocusTimer }
        set { settings.values.island.showsFocusTimer = newValue }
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

    /// Work and breaks follow each other, so a short sound is enough.
    private func announce(_ timer: CountdownTimer) {
        notch.post(IslandNotice(
            kind: .timer, title: timer.focus?.part == .longRest ? "Long Break" : timer.isBreak ? "Break" : "Focus", detail: CountdownTimer.name(timer.length),
            symbol: timer.isBreak ? "cup.and.saucer.fill" : "timer", tint: timer.isBreak ? .green : .orange
        ), for: 6)
        ringing = Task {
            for _ in 0..<2 {
                NSSound(named: "Glass")?.play()
                try? await Task.sleep(for: .seconds(0.9))
                if Task.isCancelled { return }
            }
        }
    }

    private func finish() {
        guard var timer = current else { return }
        let now = Date(), end = timer.end ?? now
        guard timer.advance(to: now) else { return update() }
        if timer.focus != nil {
            // The Mac slept through it: nobody is working or resting any more.
            guard now.timeIntervalSince(end) < CountdownTimer.grace else { return cancel() }
            timer.next(at: now)
            set(timer)
            return announce(timer)
        }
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
