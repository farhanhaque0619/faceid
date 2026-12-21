import GlanceCore
import SwiftUI

/// The notch itself: where it shows, how it opens.
struct IslandSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            Toggle(isOn: $model.preferences.island.isOn) {
                Text("Dynamic Island")
                Text("Glance stays in the notch and shows volume, brightness and battery there instead of the macOS displays.")
            }
            IslandStatusRow(model: model)
        } footer: { Text("Face unlock works the same with this on or off.") }
        if model.settings.values.island.isOn {
            Section("Where") {
                Picker("Show on", selection: $model.preferences.island.displays) {
                    ForEach(IslandPreferences.Displays.allCases, id: \.self) { Text($0.title) }
                }
                Toggle(isOn: $model.preferences.island.simulatesNotch) {
                    Text("Draw a notch on displays without one")
                    Text("Otherwise they get a small floating pill.")
                }
                Toggle("Hide in full screen", isOn: $model.preferences.island.hidesInFullScreen)
                Toggle("Hide in Mission Control", isOn: $model.preferences.island.hidesInMissionControl)
                Toggle(isOn: $model.preferences.island.hidesFromCapture) {
                    Text("Hide from screen capture")
                    Text("Newer capture apps may show it anyway. macOS doesn't let an app prevent that.")
                }
            }
            Section("Opening") {
                Toggle("Open when the pointer is on it", isOn: $model.preferences.island.opensOnHover)
                if model.settings.values.island.opensOnHover {
                    ValueSlider("After", value: $model.preferences.island.hoverDelay, in: IslandPreferences.hoverRange, step: 0.1) { String(format: "%.1f s", $0) }
                }
                Toggle("Swipe down to open, up to close", isOn: $model.preferences.island.swipeOpens)
                Toggle(isOn: $model.preferences.island.swipeSkips) {
                    Text("Swipe sideways with two fingers to skip songs")
                    Text("On the player, and on the closed notch while something plays.")
                }
                Toggle(isOn: $model.preferences.island.swipeCycles) {
                    Text("Swipe sideways with three fingers to change pages")
                    Text("On the open notch, instead of switching desktops. Pages without a song also turn with two fingers.")
                }
                Toggle("Swipe up to dismiss", isOn: $model.preferences.island.swipeDismisses)
                Toggle("Reverse sideways swipes", isOn: $model.preferences.island.naturalSwipes)
            }
            Section("Timer") {
                Toggle(isOn: $model.preferences.island.showsTimerPage) {
                    Text("Timer page")
                    Text("The last page of the notch. You can also start a timer by right-clicking the notch. It rings while your Mac is awake, or as soon as it wakes up.")
                }
            }
            Section {
                PlanStepper("Work", $model.preferences.island.focusPlan.work, FocusPlan.workRange, step: 5)
                PlanStepper("Break", $model.preferences.island.focusPlan.rest, FocusPlan.restRange, step: 1)
                PlanStepper("Long break", $model.preferences.island.focusPlan.longRest, FocusPlan.restRange, step: 5)
                PlanStepper("Long break after", $model.preferences.island.focusPlan.rounds, FocusPlan.roundsRange, step: 1, unit: "rounds")
            } header: { Text("Focus timer") } footer: { Text("Work and breaks take turns until you stop them. The same numbers are on the timer page, under Focus.") }
            Section("Microphone") {
                Toggle(isOn: $model.preferences.island.showsMutedMicrophone) {
                    Text("Remind me while the microphone is muted")
                    Text("A red microphone beside the notch. In full screen it shows only while an app is listening, as during a call.")
                }
            }
            ShortcutSection(model: model)
            Section("Shape") {
                Toggle(isOn: $model.preferences.island.showsOutline) {
                    Text("Outline")
                    Text("A thin light edge, for dark wallpapers.")
                }
                ValueSlider("Width", value: $model.preferences.island.widthAdjustment, in: IslandPreferences.adjustmentRange, step: 1) { String(format: "%+.0f pt", $0) }
                ValueSlider("Height", value: $model.preferences.island.heightAdjustment, in: IslandPreferences.adjustmentRange, step: 1) { String(format: "%+.0f pt", $0) }
            }
        }
    }
}

/// Says why the island isn't there, with the one action that would fix it.
struct IslandStatusRow: View {
    let model: AppModel

    var body: some View {
        switch model.island.status {
        case .off, .running: EmptyView()
        case .rival(let name):
            row("\(name) is using the notch", "Glance waits until you quit it. Two at once would cover each other.") {
                Button("Quit \(name)") { model.island.quitRival() }
            }
        case .keysNeedPermission:
            row("Volume and brightness keys need Accessibility", "Without it, macOS keeps showing its own displays.") {
                Button("Fix…") { model.permissions.requestAccessibility() }
            }
        case .keysGaveUp:
            row("The keys are back with macOS", "They stopped responding several times, so Glance let go of them to be safe.") {
                Button("Try Again") {
                    model.settings.values.island.isOn = false
                    model.settings.values.island.isOn = true
                }
            }
        }
    }

    private func row(_ title: String, _ detail: String, @ViewBuilder action: () -> some View) -> some View {
        LabeledContent { action() } label: {
            Label { Text(title); Text(detail) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
        }
    }
}

/// A number with arrows. Bigger steps from ten on, but always on a round number.
private struct PlanStepper: View {
    let title: String, range: ClosedRange<Int>, step: Int, unit: String
    @Binding var value: Int

    init(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>, step: Int, unit: String = "min") {
        (self.title, self.range, self.step, self.unit) = (title, range, step, unit)
        _value = value
    }

    var body: some View {
        LabeledContent(title) {
            Stepper { Text("\(value) \(value == 1 && unit == "rounds" ? "round" : unit)").monospacedDigit() } onIncrement: { move(1) } onDecrement: { move(-1) }
        }
    }

    private func move(_ direction: Int) {
        let size = value < 10 || (value == 10 && direction < 0) ? 1 : step
        value = min(max(value + direction * size, range.lowerBound), range.upperBound)
    }
}

/// What is playing: where it comes from and how it shows.
struct MediaSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        let options = model.settings.values.island.media, service = model.island.media
        if !model.settings.values.island.isOn {
            Section { Text("Turn on Dynamic Island under Notch first.").foregroundStyle(.secondary) }
        } else {
            Section {
                Toggle(isOn: $model.preferences.island.media.isOn) {
                    Text("Now Playing")
                    Text("Music, podcasts and videos from any app. The player is a page of the notch, and opens first while something plays.")
                }
                if options.isOn, service.state == .unavailable {
                    Label { Text("Not available"); Text("This macOS version doesn't tell Glance what is playing.") } icon: {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    }
                }
            }
            if options.isOn {
                Section {
                    Picker(selection: Binding(get: { options.defaultSource }, set: { service.makeDefault($0) })) {
                        ForEach(service.choices) { Text($0.name).tag($0.id) }
                    } label: {
                        Text("Default source")
                        Text("Whatever starts playing shows up by itself. When nothing plays, Glance goes back to this app.")
                    }
                    if let current = service.current { LabeledContent("Showing now", value: current.name) }
                } footer: { Text("You can also change it by right-clicking the notch.") }
                Section("Beside the notch") {
                    Toggle("Show the cover and a waveform while something plays", isOn: $model.preferences.island.media.showsBesideNotch)
                    if options.showsBesideNotch {
                        Picker("Waveform", selection: $model.preferences.island.media.wave) {
                            ForEach(IslandPreferences.Media.Wave.allCases, id: \.self) { Text($0.title) }
                        }
                        .pickerStyle(.segmented)
                        ValueSlider("After pausing, stay for", value: $model.preferences.island.media.lingers, in: IslandPreferences.Media.lingerRange, step: 1) { "\(Int($0)) s" }
                    }
                    Toggle(isOn: $model.preferences.island.media.peeks) {
                        Text("Show the name of a new song")
                        Text("For a moment, below the notch.")
                    }
                    if options.peeks {
                        ValueSlider("For", value: $model.preferences.island.media.peekDuration, in: IslandPreferences.Media.peekRange, step: 0.5) { String(format: "%.1f s", $0) }
                    }
                }
                Section("Player") {
                    Picker(selection: $model.preferences.island.media.leftButton) {
                        ForEach(PlayerOption.allCases, id: \.self) { Text($0.title) }
                    } label: {
                        Text("Left button")
                        Text("It is dimmed when an app doesn\u{2019}t offer this. Spotify doesn\u{2019}t let other apps change favorites.")
                    }
                    Picker(selection: $model.preferences.island.media.bar) {
                        ForEach(IslandPreferences.Media.Wave.allCases, id: \.self) { Text($0.title) }
                    } label: {
                        Text("Progress bar")
                        Text("In the notch, in full screen and on the lock screen.")
                    }
                    .pickerStyle(.segmented)
                }
                Section("On the lock screen") {
                    Toggle(isOn: $model.preferences.island.media.showsOnLockScreen) {
                        Text("Show the player while your Mac is locked")
                        Text("Play, pause, skip and the position. Anyone at your Mac can see the song and use these buttons.")
                    }
                    if options.showsOnLockScreen {
                        ValueSlider("Height on the screen", value: Binding(
                            get: { 1 - model.settings.values.island.media.lockScreenHeight }, set: { model.settings.values.island.media.lockScreenHeight = 1 - $0 }
                        ), in: (1 - IslandPreferences.Media.heightRange.upperBound)...(1 - IslandPreferences.Media.heightRange.lowerBound), step: 0.01) { "\(Int(($0 * 100).rounded()))%" }
                    }
                }
                Section {
                    LabeledContent {
                        Button("Open") { model.island.fullScreen.open() }.disabled(service.current == nil)
                    } label: {
                        Text("Full-screen player")
                        Text("Right-click the notch to open it. Escape closes it, Space plays and pauses, the arrow keys skip.")
                    }
                    Toggle(isOn: $model.preferences.island.media.opensWhenIdle) {
                        Text("Use it as a screen saver")
                        Text("Opens by itself while music plays and nobody touches your Mac, also over a full-screen app. Any key or movement closes it. It stays away while another app keeps the display on, as for a film, a call or a presentation.")
                    }
                    if options.opensWhenIdle {
                        Picker("After", selection: $model.preferences.island.media.idleTime) {
                            ForEach(IslandPreferences.Media.idleChoices, id: \.self) { Text($0 < 60 ? "\(Int($0)) seconds" : $0 == 60 ? "1 minute" : "\(Int($0 / 60)) minutes").tag($0) }
                        }
                        Toggle(isOn: $model.preferences.island.media.keepsDisplayOn) {
                            Text("Keep the display on meanwhile")
                            Text("Your Mac then doesn\u{2019}t lock itself while the screen saver shows. Without this, the display goes dark when it always does.")
                        }
                    }
                }
            }
        }
    }
}

/// Volume, display brightness and keyboard light.
struct LevelSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        if !model.settings.values.island.isOn {
            Section { Text("Turn on Dynamic Island under Notch first.").foregroundStyle(.secondary) }
        } else {
            LevelSection(title: "Sound", kind: .sound, level: $model.preferences.island.sound, model: model) {
                Toggle(isOn: $model.preferences.island.showsOutputDevice) {
                    Text("Show the output device")
                    Text("AirPods, headphones or the Mac in place of a speaker.")
                }
            }
            LevelSection(title: "Display", kind: .display, level: $model.preferences.island.display, model: model) {}
            LevelSection(title: "Keyboard Light", kind: .keyboard, level: $model.preferences.island.keyboard, model: model) {}
            Section {
                Toggle(isOn: $model.preferences.island.overshoots) {
                    Text("Stretch at the ends")
                    Text("The notch gives a little when you press a key that can't go further.")
                }
            }
        }
    }
}

private struct LevelSection<Extra: View>: View {
    let title: String
    let kind: LevelKind
    @Binding var level: IslandPreferences.Level
    let model: AppModel
    @ViewBuilder let extra: Extra

    var body: some View {
        Section(title) {
            Toggle("Show in the notch", isOn: $level.isOn)
            if level.isOn {
                Picker("Bar", selection: $level.style) {
                    ForEach(IslandPreferences.BarStyle.choices(for: kind), id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                Picker("Movement", selection: $level.speed) {
                    ForEach(IslandPreferences.Speed.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                ValueSlider("Stay for", value: $level.duration, in: IslandPreferences.Level.durationRange, step: 0.1) { String(format: "%.1f s", $0) }
                Toggle("Show the percentage", isOn: $level.showsPercentage)
                Toggle("Hide the name", isOn: $level.hidesLabel)
                extra
                Button("Preview") { model.notch.show(LevelReading(kind: kind, value: 0.6, symbol: kind == .sound ? "airpodspro" : nil)) }
            }
        }
    }
}

struct BatterySettings: View {
    @Bindable var model: AppModel

    var body: some View {
        if !model.settings.values.island.isOn {
            Section { Text("Turn on Dynamic Island under Notch first.").foregroundStyle(.secondary) }
        } else {
            Section {
                Toggle(isOn: $model.preferences.island.battery.isOn) {
                    Text("Show battery changes in the notch")
                    Text("When you connect or disconnect power, and when the battery is full.")
                }
                if model.settings.values.island.battery.isOn {
                    ValueSlider("Stay for", value: $model.preferences.island.battery.duration, in: IslandPreferences.Battery.durationRange, step: 0.5) { String(format: "%.1f s", $0) }
                    Toggle("Low Power Mode on and off", isOn: $model.preferences.island.battery.showsLowPowerMode)
                    Toggle("Warn when the battery is low", isOn: $model.preferences.island.battery.warnsWhenLow)
                    if model.settings.values.island.battery.warnsWhenLow {
                        ValueSlider("Low means", value: Binding(
                            get: { Double(model.settings.values.island.battery.threshold) }, set: { model.settings.values.island.battery.threshold = Int($0) }
                        ), in: 5...50, step: 5) { "\(Int($0))%" }
                        Toggle("Play a sound with the warning", isOn: $model.preferences.island.battery.playsSound)
                    }
                    Button("Preview") {
                        model.notch.post(IslandNotice(kind: .battery, title: "Charging", detail: "80%", symbol: "battery.100percent.bolt", tint: .green), for: 2.5)
                    }
                }
            }
            Section {
                Toggle(isOn: $model.preferences.island.battery.showsDevices) {
                    Text("Headphones, mouse, trackpad and keyboard")
                    Text("AirPods and their case, Magic accessories and others that share their level with your Mac.")
                }
                Toggle(isOn: $model.preferences.island.battery.showsPhones) {
                    Text("iPhone and iPad")
                    Text("Exact while connected by cable and trusted, or over Wi-Fi if you turn that on for the device in Finder. Otherwise a rough level such as ~50%, for an iPhone or cellular iPad nearby.")
                }
            } header: { Text("On the date page") }
            Section("Other devices") {
                Toggle(isOn: $model.preferences.island.battery.warnsForDevices) {
                    Text("Warn when a device runs low")
                    Text("Once for each, at \(model.settings.values.island.battery.threshold)%.")
                }
                Toggle(isOn: $model.preferences.island.battery.announcesConnections) {
                    Text("Show AirPods and headphones when they connect")
                    Text("With their battery, if they share it. Also Bluetooth speakers.")
                }
                if model.settings.values.island.battery.announcesConnections {
                    Picker(selection: $model.preferences.island.battery.showsModels) {
                        Text("3D models").tag(true)
                        Text("Symbols").tag(false)
                    } label: {
                        Text("Style")
                        Text("Turning in 3D: AirPods, AirPods Pro, AirPods Max and Beats Studio.")
                    }
                    .pickerStyle(.segmented)
                    Button("Preview") { model.island.previewConnection() }
                }
            }
        }
    }
}

/// A slider that says its value.
struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, format: @escaping (Double) -> String) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.format = format
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: range).frame(width: 180)
                    .accessibilityLabel(title).accessibilityValue(format(value))
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
        }
    }
}
