import AppKit
import GlanceCore

/// Connects the keyboard, the hardware and the battery to the notch. Runs only while
/// the Dynamic Island is on and no other notch app is.
@Observable
final class IslandServices {
    /// Why the island is or isn't there, for Settings.
    enum Status: Equatable { case off, rival(String), running, keysNeedPermission, keysGaveUp }

    private(set) var status = Status.off
    let media: MediaService
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let notch: NotchController
    @ObservationIgnored private let rivals: NotchRivals
    @ObservationIgnored private let tap = MediaKeyTap()
    @ObservationIgnored private let swipes = SwipeTap()
    @ObservationIgnored private let devices = DeviceBatteries()
    @ObservationIgnored private let power = PowerMonitor()
    @ObservationIgnored private let sound = SoundControl()
    @ObservationIgnored private let display = DisplayControl()
    @ObservationIgnored private let keyboard = KeyboardControl()
    @ObservationIgnored private var overshoot = Overshoot()
    @ObservationIgnored private var battery = BatteryWatch()
    @ObservationIgnored private var keyboardBefore = 0.5
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isLocked = false
    @ObservationIgnored private var token: (any NSObjectProtocol)?

    init(settings: SettingsStore, notch: NotchController, rivals: NotchRivals = NotchRivals(), bridge: MediaBridge = MediaBridge()) {
        self.settings = settings
        media = MediaService(settings: settings, notch: notch, bridge: bridge)
        self.rivals = rivals
        self.notch = notch
        rivals.onChange = { [weak self] in self?.update() }
        tap.onPress = { [weak self] in self?.pressed($0, $1) }
        tap.onStateChange = { [weak self] state in
            // Both need the same permission, and neither may outlive it.
            if state != .running { self?.swipes.stop() }
            self?.updateStatus()
        }
        swipes.onSwipe = { [weak notch] in notch?.swipe($0) }
        swipes.onFingers = { [weak notch] in notch?.cancelTwoFingerSwipe() }
        devices.onChange = { [weak notch] in notch?.update(devices: $0) }
        sound.onDeviceChange = { [weak self] in
            self?.updateKeys()
            if let self { self.notch.pages.levels[.sound] = self.sound.read() }
        }
        power.onChange = { [weak self] in self?.batteryChanged($0) }
        power.onLowPowerMode = { [weak self] in self?.lowPowerChanged($0) }
        notch.pages.onOpen = { [weak self] in self?.opened() }
        notch.pages.onClose = { [weak self] in self?.closed() }
        notch.pages.onSet = { [weak self] in self?.slide($0, to: $1) }
        notch.pages.showOutputs = { [weak self] in self?.showOutputs() }
        notch.mediaMenu = { [weak self] in self?.media.menu() }
        notch.onSkip = { [weak self] in self?.media.send($0 ? .next : .previous) }
        token = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateKeys() }
        }
    }

    private var options: IslandPreferences { settings.values.island }

    /// Call at launch and when a setting changes.
    func update() {
        let wanted = options.isOn && rivals.running == nil
        notch.update(isSuspended: rivals.running != nil)
        if wanted, !isRunning {
            isRunning = true
            sound.start()
            battery = BatteryWatch()
            power.start()
            tap.start()
        } else if !wanted, isRunning {
            isRunning = false
            closed()
            tap.stop()
            power.stop()
            sound.stop()
        }
        media.update(wanted: wanted)
        updateKeys()
        updateStatus()
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        // The lock screen's keys belong to macOS.
        updateKeys()
    }

    /// Ends the other notch app, when the user presses the button that says so.
    func quitRival() { rivals.running?.terminate() }

    private func updateStatus() {
        let new: Status = if !options.isOn { .off } else if let rival = rivals.running { .rival(rival.localizedName ?? "Another notch app") } else {
            switch tap.state {
            case .noPermission: .keysNeedPermission
            case .gaveUp: .keysGaveUp
            case .off, .running: .running
            }
        }
        if new != status { status = new }
    }

    // MARK: Levels

    private func control(_ kind: LevelKind) -> (any LevelControl)? {
        switch kind {
        case .sound: sound
        case .display: display
        case .keyboard: keyboard
        }
    }

    /// Keys for things that Glance can't change, or shouldn't, stay with macOS.
    private func updateKeys() {
        guard isRunning, !isLocked else { return tap.handled = [] }
        tap.handled = Set(LevelKind.allCases.filter { options[$0].isOn && control($0)?.read() != nil })
    }

    /// Also when a page is turned.
    private func opened() {
        notch.pages.battery = PowerMonitor.read()
        for kind in LevelKind.allCases { notch.pages.levels[kind] = control(kind)?.read() }
        devices.start(devices: options.battery.showsDevices, phones: options.battery.showsPhones)
        // Without the permission, or once the keys were given up, the swipes stay with macOS too.
        if options.swipeCycles, tap.state == .running { swipes.start() }
        media.prepare()
    }

    private func closed() {
        swipes.stop()
        devices.stop()
    }

    private func showOutputs() {
        let menu = NSMenu()
        for output in sound.outputs() {
            let item = NSMenuItem.running(output.name, symbol: output.symbol) { [weak self] in self?.sound.select(output.id) }
            item.state = output.isCurrent ? .on : .off
            menu.addItem(item)
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No outputs", action: nil, keyEquivalent: "") }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func slide(_ kind: LevelKind, to value: Double) {
        guard let control = control(kind) else { return }
        control.set(value)
        if kind == .keyboard, value > 0 { keyboardBefore = value }
        if var reading = notch.pages.levels[kind] ?? control.read() {
            reading.value = value
            reading.isMuted = false
            notch.pages.levels[kind] = reading
        }
    }

    private func pressed(_ press: MediaKeyPress, _ modifiers: KeyModifiers) {
        let kind = press.key.level
        guard press.isDown else {
            // On release, so holding the key makes one click and not twenty.
            if kind == .sound, press.key != .mute { SoundControl.playClick(shift: modifiers == .shift) }
            return
        }
        guard let control = control(kind), var reading = control.read() else { return }
        var stretch = 0.0
        switch press.key {
        case .mute:
            guard !press.isRepeat else { return }
            reading.isMuted.toggle()
            sound.setMuted(reading.isMuted)
        case .keyboardToggle:
            guard !press.isRepeat else { return }
            if reading.value > 0 { keyboardBefore = reading.value }
            reading.value = reading.value > 0 ? 0 : keyboardBefore
            control.set(reading.value)
        default:
            let direction = press.key.direction
            let (level, hitEnd) = LevelStep.move(reading.value, direction: direction, step: LevelStep.size(modifiers))
            if hitEnd, options.overshoots { stretch = overshoot.press(direction: direction, at: MonotonicClock.now()) }
            reading.value = level
            reading.isMuted = false
            control.set(level)
        }
        notch.show(reading, on: kind == .display ? display?.target : nil, overshoot: stretch)
    }

    // MARK: Battery

    private func batteryChanged(_ state: BatteryWatch.State) {
        notch.pages.battery = state
        guard let notice = battery.update(state, threshold: options.battery.threshold), options.battery.isOn else { return }
        let isWarning = notice.title == "Low Battery"
        if isWarning, !options.battery.warnsWhenLow { return }
        notch.post(notice, for: options.battery.duration)
        if isWarning, options.battery.playsSound { NSSound(named: "Funk")?.play() }
    }

    private func lowPowerChanged(_ isOn: Bool) {
        guard options.battery.isOn, options.battery.showsLowPowerMode else { return }
        notch.post(
            IslandNotice(kind: .lowPower, title: "Low Power Mode", detail: isOn ? "On" : "Off", symbol: "battery.50percent", tint: isOn ? .yellow : .plain),
            for: options.battery.duration
        )
    }
}
