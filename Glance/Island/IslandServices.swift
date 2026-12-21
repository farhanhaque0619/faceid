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
    let timer: TimerService
    @ObservationIgnored let fullScreen: FullScreenPlayer
    @ObservationIgnored private let lockScreen: LockScreenPlayer
    @ObservationIgnored private let awake = KeepAwake()
    @ObservationIgnored private let microphone = Microphone()
    @ObservationIgnored let hotkeys = Hotkeys()
    @ObservationIgnored private var saver: PlayerSaver?
    @ObservationIgnored private let alerts = DeviceBatteries()
    @ObservationIgnored private var watch = DeviceWatch()
    @ObservationIgnored private var check: Timer?
    @ObservationIgnored private var connections = ConnectionWatch()
    @ObservationIgnored private var accessories: DeviceBatteries.Listener?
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
        let media = MediaService(settings: settings, notch: notch, bridge: bridge)
        self.media = media
        timer = TimerService(settings: settings, notch: notch)
        fullScreen = FullScreenPlayer(media: media)
        lockScreen = LockScreenPlayer(media: media, settings: settings, notch: notch)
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
            self?.lookForConnections()
        }
        sound.onListChange = { [weak self] in self?.lookForConnections() }
        power.onChange = { [weak self] in self?.batteryChanged($0) }
        power.onLowPowerMode = { [weak self] in self?.lowPowerChanged($0) }
        notch.pages.onOpen = { [weak self] in self?.opened() }
        notch.pages.onClose = { [weak self] in self?.closed() }
        notch.pages.onSet = { [weak self] in self?.slide($0, to: $1) }
        notch.pages.showOutputs = { [weak self] in self?.showOutputs() }
        notch.mediaMenu = { [weak self] in self?.media.menu() }
        notch.actions = { [weak self] in self?.menuItems() ?? [] }
        notch.onAcknowledge = { [weak self] in self?.timer.acknowledge(isDismissed: $0) }
        notch.pages.timer = timer
        connectSwitches()
        saver = PlayerSaver(media: media, player: fullScreen, settings: settings) { [weak notch] in notch?.isOpen ?? false }
        hotkeys.onPress = { [weak self] in self?.pressed($0) }
        media.onPublish = { [weak self] in
            self?.fullScreen.update()
            self?.saver?.update()
            self?.lockScreen.update()
        }
        fullScreen.onChange = { [weak self, weak notch] in
            notch?.coveredDisplay = $0
            self?.saver?.update()
        }
        fullScreen.state.showOutputs = { [weak self] in self?.showOutputs() }
        notch.onSkip = { [weak self] in self?.media.skip(forward: $0) }
        token = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateKeys() }
        }
    }

    private var options: IslandPreferences { settings.values.island }

    private func connectSwitches() {
        let pages = notch.pages
        pages.onKeepAwake = { [weak self] in self?.awake.set($0) }
        pages.onMuteMicrophone = { [weak self] in self?.microphone.setMuted($0) }
        fullScreen.state.onKeepAwake = { [weak self] in self?.awake.set($0) }
        awake.onChange = { [weak self] in
            guard let self else { return }
            pages.isKeptAwake = awake.isOn
            fullScreen.state.isKeptAwake = awake.isOn
        }
        microphone.onChange = { [weak self] in self?.microphoneChanged() }
    }

    private func microphoneChanged() {
        Wakeups.note("microphone")
        let isMuted = microphone.isMuted
        if notch.pages.isMicrophoneMuted != isMuted { notch.pages.isMicrophoneMuted = isMuted }
        notch.update(isMuted: isRunning && isMuted == true, isInUse: microphone.isInUse)
    }

    /// One of the key combinations.
    private func pressed(_ action: ShortcutAction) {
        guard isRunning, !isLocked else { return }
        switch action {
        case .openNotch: notch.toggle()
        case .fullScreen:
            if fullScreen.isOpen { return fullScreen.close() }
            guard media.current != nil else { return notch.post(IslandNotice(kind: .info, title: "Nothing Playing", symbol: "music.note"), for: 1.8) }
            fullScreen.open(on: pointerScreen)
        case .muteMicrophone:
            guard let isMuted = microphone.isMuted else { return notch.post(IslandNotice(kind: .microphone, title: "No Microphone to Mute", symbol: "mic.slash"), for: 2) }
            microphone.setMuted(!isMuted)
            notch.post(IslandNotice(kind: .microphone, title: "Microphone", detail: isMuted ? "On" : "Off", symbol: isMuted ? "mic.fill" : "mic.slash.fill", tint: isMuted ? .green : .red), for: 1.8)
        }
    }

    private var pointerScreen: NSScreen? { NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main }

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
            microphone.start()
            connections = ConnectionWatch()
            accessories = DeviceBatteries.Listener { [weak self] in self?.lookForConnections() }
            lookForConnections()
            timer.restore()
            watch = DeviceWatch()
            checkDevices()
        } else if !wanted, isRunning {
            isRunning = false
            closed()
            fullScreen.close(animated: false)
            awake.set(false)
            accessories?.stop()
            accessories = nil
            microphone.restore()
            microphone.stop()
            check?.invalidate()
            check = nil
            alerts.stop()
            tap.stop()
            power.stop()
            sound.stop()
        }
        let options = options.battery
        devices.follow(wanted && options.showsPhones)
        alerts.follow(wanted && options.showsPhones && options.warnsForDevices)
        media.update(wanted: wanted)
        lockScreen.update()
        saver?.update(isRunning: wanted, isLocked: isLocked)
        hotkeys.update(self.options.shortcuts, isWanted: wanted && !isLocked)
        microphoneChanged()
        updateKeys()
        updateStatus()
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        // The lock screen's keys belong to macOS.
        updateKeys()
        awake.setLocked(locked)
        if locked { fullScreen.close(animated: false) } else if isRunning { checkDevices() }
        lockScreen.setLocked(locked && isRunning)
        saver?.update(isLocked: locked)
        hotkeys.update(options.shortcuts, isWanted: isRunning && !locked)
    }

    /// Something that a restart of Glance would interrupt.
    var isBusy: Bool { fullScreen.isOpen || awake.isOn || microphone.isMutedByGlance || notch.isOpen }

    /// Glance is quitting.
    func shutDown() { microphone.restore() }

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
        notch.pages.isMicrophoneMuted = microphone.isMuted
        devices.start(devices: options.battery.showsDevices, phones: options.battery.showsPhones)
        // Without the permission, or once the keys were given up, the swipes stay with macOS too.
        if options.swipeCycles, tap.state == .running { swipes.start() }
        media.prepare()
    }

    private func closed() {
        swipes.stop()
        devices.stop()
        // The page with "Again" has been seen.
        timer.acknowledge(isDismissed: true)
    }

    // MARK: Right-click

    private func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if media.current != nil {
            items.append(NSMenuItem.running("Full Screen Player", symbol: "arrow.up.left.and.arrow.down.right") { [weak self] in
                if let self { fullScreen.open(on: pointerScreen) }
            })
        }
        if let current = timer.current {
            items.append(NSMenuItem.running(current.focus == nil ? "Cancel Timer" : "Stop Focus", symbol: "timer") { [weak self] in self?.timer.cancel() })
        } else {
            let start = NSMenuItem(title: "Start Timer", action: nil, keyEquivalent: ""), choices = NSMenu()
            start.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
            for minutes in CountdownTimer.presets { choices.addItem(NSMenuItem.running(CountdownTimer.name(Double(minutes) * 60)) { [weak self] in self?.timer.start(minutes: minutes) }) }
            choices.addItem(.separator())
            choices.addItem(NSMenuItem.running("Focus, \(timer.plan.work) and \(timer.plan.rest) min") { [weak self] in self?.timer.startFocus() })
            start.submenu = choices
            items.append(start)
        }
        let keep = NSMenuItem.running("Keep Awake", symbol: "cup.and.saucer") { [weak self] in if let self { awake.set(!awake.isOn) } }
        keep.state = awake.isOn ? .on : .off
        items.append(keep)
        if let isMuted = microphone.isMuted {
            let mute = NSMenuItem.running("Mute Microphone", symbol: "mic.slash") { [weak self] in self?.microphone.setMuted(!isMuted) }
            mute.state = isMuted ? .on : .off
            items.append(mute)
        }
        return items
    }

    // MARK: Devices

    /// The battery of headphones, by the name they have as a sound output.
    private func battery(of output: SoundControl.Output) -> DeviceBattery? {
        let name = DeviceWatch.connected(output.name, symbol: "", battery: nil).title
        return DeviceBatteries.readAccessories().first { $0.kind == .headphones && $0.name == name }
    }

    private func headphones() -> [ConnectionWatch.Headphones] {
        sound.outputs().filter(\.isWireless).map { ConnectionWatch.Headphones(name: $0.name, isCurrent: $0.isCurrent, isCharging: battery(of: $0)?.isCharging) }
    }

    /// Something changed that may mean that headphones are in use now: the list of sound
    /// outputs, the chosen one, or whether an accessory charges.
    private func lookForConnections() {
        Wakeups.note("headphones")
        guard isRunning, let name = connections.update(headphones(), at: MonotonicClock.now()), options.battery.announcesConnections else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(ConnectionWatch.patience))
            guard let self, isRunning, connections.confirm(name, in: headphones()), let output = sound.outputs().first(where: { $0.name == name && $0.isWireless }) else { return }
            await connected(output)
        }
    }

    /// AirPods, headphones or a speaker are in use. Their battery may follow a moment later.
    private func connected(_ output: SoundControl.Output) async {
        let model = options.battery.showsModels ? IslandNotice.Model(name: output.name, symbol: output.symbol) : nil
        if let model { await DeviceModels.prepare(model) }
        var battery: DeviceBattery?
        for _ in 0..<6 where battery == nil {
            battery = self.battery(of: output)
            if battery == nil { try? await Task.sleep(for: .milliseconds(400)) }
        }
        if isRunning { announce(DeviceWatch.connected(output.name, symbol: output.symbol, battery: battery), model) }
    }

    private func announce(_ notice: IslandNotice, _ model: IslandNotice.Model?) {
        var notice = notice
        notice.model = model
        notch.post(notice, for: model == nil ? 3.5 : 4.5)
        Task {
            // The pictures are only worth their memory while they show.
            try? await Task.sleep(for: .seconds(12))
            DeviceModels.forget()
        }
    }

    /// For the button in Settings.
    func previewConnection() {
        let model = options.battery.showsModels ? IslandNotice.Model.airPodsPro : nil
        Task {
            if let model { await DeviceModels.prepare(model) }
            announce(IslandNotice(kind: .connection, title: "AirPods", detail: "85%", symbol: "airpodspro", tint: .battery(85)), model)
        }
    }

    /// Looks for devices that run low: now, after unlocking, and every quarter of an hour.
    private func checkDevices() {
        check?.invalidate()
        check = nil
        let options = options.battery
        guard isRunning, options.warnsForDevices, options.showsDevices || options.showsPhones else { return }
        let next = Timer.scheduledTimer(withTimeInterval: 900, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.checkDevices() } }
        next.tolerance = 180
        check = next
        guard !isLocked else { return }
        var found: [DeviceBattery] = []
        alerts.onChange = { found = $0 }
        alerts.start(devices: options.showsDevices, phones: options.showsPhones)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self else { return }
            alerts.stop()
            if isRunning, !isLocked, let notice = watch.update(found, threshold: self.options.battery.threshold) { notch.post(notice, for: self.options.battery.duration) }
        }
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
        awake.batteryChanged(percentage: state.percentage, isPluggedIn: state.isPluggedIn)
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
