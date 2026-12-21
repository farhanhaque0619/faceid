// Checks the parts of the island that only show in a running app: where clicks go, what
// a hang at the lock screen leads to, what happens without permission, and what
// waiting costs. Reads the Mac's levels and changes none. Run by scripts/island-check.sh.
import AppKit
import Carbon.HIToolbox
import GlanceCore
import IOKit.pwr_mgt
import os
import SwiftUI

@main
enum IslandCheck {
    private static var failures = 0

    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        if CommandLine.arguments.contains("hang") { return hang() }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            await run()
            print(failures == 0 ? "All island checks passed" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        if !passed { failures += 1 }
        print("  \(passed ? "ok   " : "FAIL ") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    private static func nap(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// A main thread that stops answering, as a child process.
    private static func hang() {
        let watchdog = LockScreenWatchdog()
        watchdog.start()
        // Healthy for longer than the limit first, so that a working app isn't ended.
        RunLoop.main.run(until: Date().addingTimeInterval(LockScreenWatchdog.limit + 1.5))
        print("healthy")
        sleep(30)
        exit(3)
    }

    private static func run() async {
        guard let defaults = UserDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: "glance-island-\(UUID().uuidString)").path),
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let hung = Process(), pipe = Pipe(), started = Date()
        hung.executableURL = URL(filePath: CommandLine.arguments[0])
        hung.arguments = ["hang"]
        hung.standardOutput = pipe
        hung.standardError = FileHandle.nullDevice
        let ended = OSAllocatedUnfairLock(initialState: Date?.none)
        hung.terminationHandler = { _ in ended.withLock { $0 = Date() } }
        try? hung.run()

        print("Hardware, read only")
        let sound = SoundControl().read(), display = DisplayControl()?.read(), keyboard = KeyboardControl()?.read()
        check("sound", sound != nil, sound.map { "\($0.percentage)%\($0.isMuted ? " muted" : "") \($0.name ?? "") [\($0.symbol ?? "")]" } ?? "no control, keys stay with macOS")
        check("display", display != nil, display.map { "\($0.percentage)%" } ?? "no control, keys stay with macOS")
        print("        keyboard light: \(keyboard.map { "\($0.percentage)%" } ?? "none"), battery: \(PowerMonitor.read().map { "\($0.percentage)%\($0.isPluggedIn ? " plugged in" : "")" } ?? "none"), full-screen displays: \(FullScreen.displays().count)")

        checkSwipes()
        await checkDevices()
        await checkSwitches()
        await checkPlayers(defaults, screen)
        await checkShortcutsAndSaver()

        print("Other notch apps")
        let running = NSWorkspace.shared.runningApplications.first { NotchRivals.known.contains($0.bundleIdentifier ?? "") }
        let settings = SettingsStore(defaults: defaults)
        settings.values.island.isOn = true
        // Nobody should open it by accident while this runs.
        settings.values.island.opensOnHover = false
        // Whatever app is in front now.
        settings.values.island.hidesInFullScreen = false
        let quiet = NotchController(settings: settings), waiting = IslandServices(settings: settings, notch: quiet)
        waiting.update()
        if let running {
            check("stays away from \(running.localizedName ?? "")", waiting.status == .rival(running.localizedName ?? ""), "\(waiting.status)")
            check("has no window meanwhile", windows().isEmpty)
        } else { print("        none running, so nothing to check") }
        settings.values.island.isOn = false
        waiting.update()
        check("turning it off leaves no window", windows().isEmpty && waiting.status == .off)

        print("Keys without permission")
        settings.values.island.isOn = true
        let notch = NotchController(settings: settings), island = IslandServices(settings: settings, notch: notch, rivals: NotchRivals(known: []))
        island.update()
        if AXIsProcessTrusted() { print("        this tool has the permission, so nothing to check") } else {
            check("says so and leaves the keys alone", island.status == .keysNeedPermission, "\(island.status)")
        }

        print("Clicks")
        await nap(0.5)
        guard let window = windows().first else { return check("the island has a window", false) }
        let top = screen.frame.maxY, middle = screen.frame.midX, size = IslandAnchor(screen: screen).size
        func isOurs(_ dx: CGFloat, _ down: CGFloat) -> Bool { NSWindow.windowNumber(at: CGPoint(x: middle + dx, y: top - down), belowWindowWithWindowNumber: 0) == window.windowNumber }
        let number = NSWindow.windowNumber(at: CGPoint(x: middle, y: top - size.height / 2), belowWindowWithWindowNumber: 0)
        let owner = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]])?.first?[kCGWindowOwnerPID as String] as? pid_t
        // Another notch app draws in exactly this place. In the real app, Glance isn't there then.
        check("the notch itself is Glance's", isOurs(0, size.height / 2) || (running != nil && owner == running?.processIdentifier),
              isOurs(0, size.height / 2) ? "" : "covered by \(running?.localizedName ?? "another window") right now")
        check("the menu bar beside it isn't", !isOurs(-size.width / 2 - 30, 12) && !isOurs(size.width / 2 + 30, 12))
        check("what is below it isn't", !isOurs(0, size.height + 30) && !isOurs(0, 200))
        notch.show(LevelReading(kind: .sound, value: 0.5, symbol: "airpodspro"))
        await nap(0.8)
        check("a level takes only its own strip", isOurs(-size.width / 2 - 30, 12) && !isOurs(0, size.height + 20) && !isOurs(-size.width / 2 - 160, 12))
        await nap(1.6)
        check("and gives it back", !isOurs(-size.width / 2 - 30, 12))
        check("the window can't take the keyboard", !window.canBecomeKey && !window.canBecomeMain)

        settings.values.island.hidesInFullScreen = true
        notch.update(isSuspended: false)
        await nap(0.8)
        let isCovered = FullScreen.displays().contains(screen.displayID ?? 0)
        check(isCovered ? "hides from the full-screen app that is in front" : "stays, as no app is full screen", windows().isEmpty == isCovered)
        settings.values.island.hidesInFullScreen = false
        notch.update(isSuspended: false)
        await nap(1)

        // While System Settings is open, the permission is checked once a second.
        print("Waiting\(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty ? "" : ", with System Settings open")")
        // The first look at the devices loads a few frameworks. What counts is what goes on after that.
        let first = usage()
        await nap(8)
        Wakeups.reset()
        let before = usage()
        print(String(format: "        settling down: %.0f ms of work in 8 s", (before.cpu - first.cpu) * 1000))
        await nap(20)
        let after = usage()
        print(String(format: "        20 s: %.4f%% of one core, %d wakeups", (after.cpu - before.cpu) / 20 * 100, after.wakeups - before.wakeups))
        print("        because of: \(Wakeups.counts.isEmpty ? "nothing of Glance's" : Wakeups.counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        // Switching desktops or apps meanwhile is work that you caused, and it is reported as such.
        // Headphones that connect show a notice, with frames to read; about 0.1 s of work.
        let outside = ["desktops or screens", "apps opened or quit", "headphones", "notch"], ownOnly = Wakeups.counts.filter { !outside.contains($0.key) }.isEmpty
        let events = max(outside.dropLast().reduce(0) { $0 + Wakeups.counts[$1, default: 0] }, 1), cost = after.cpu - before.cpu
        check("costs nothing worth mentioning", cost / 20 < 0.001 || (ownOnly && cost / Double(events) < 0.08),
              cost / 20 < 0.001 ? "" : String(format: "%.0f ms for each thing you did", cost / Double(events) * 1000))
        settings.values.island.isOn = false
        island.update()
        await nap(1)
        check("turning it off removes the window", windows().isEmpty)

        print("A hang at the lock screen")
        hung.waitUntilExit()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check("a working app is left alone", said.contains("healthy"))
        check("a hung one is ended", hung.terminationStatus == EX_SOFTWARE, String(format: "status %d, %.1f s after it stopped answering", hung.terminationStatus, (ended.withLock { $0 } ?? Date()).timeIntervalSince(started) - LockScreenWatchdog.limit - 1.5))
    }

    /// The events macOS sends for a swipe with three fingers, made up here and never posted.
    private static func dockEvent(motion: Int64 = 1, phase: Int64, progress: Double = 0, kind: Int64 = 23) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        // The type comes first: without it the other fields don't stay.
        for (field, value) in [(UInt32(55), Int64(SwipeGesture.dockControl)), (110, kind), (123, motion), (132, phase)] { if let field = CGEventField(rawValue: field) { event.setIntegerValueField(field, value: value) } }
        for field in [UInt32(124), 129] { if let field = CGEventField(rawValue: field) { event.setDoubleValueField(field, value: progress) } }
        return event
    }

    private static func checkSwipes() {
        print("Swipes with three fingers")
        func run(_ passesEnd: Bool, _ steps: [(phase: Int64, progress: Double)], motion: Int64 = 1, kind: Int64 = 23, fingers: [Double] = []) -> (kept: [Bool], end: CGEvent?, news: [SwipeGesture.News]) {
            var gesture = SwipeGesture(), kept: [Bool] = [], end: CGEvent?, news: [SwipeGesture.News] = []
            gesture.passesEnd = passesEnd
            for x in fingers { if let one = gesture.follow([(x, 0.5), (x + 0.1, 0.5), (x + 0.2, 0.5)]) { news.append(one) } }
            for step in steps {
                guard let event = dockEvent(motion: motion, phase: step.phase, progress: step.progress, kind: kind) else { continue }
                let (verdict, one) = gesture.receive(type: SwipeGesture.dockControl, event)
                kept.append(verdict == .keep)
                if let one { news.append(one) }
                end = event
            }
            return (kept, end, news)
        }
        func number(_ event: CGEvent?, _ field: UInt32) -> Double? { CGEventField(rawValue: field).flatMap { event?.getDoubleValueField($0) } }
        let whole: [(phase: Int64, progress: Double)] = [(1, 0), (2, 0.2), (2, 0.5), (4, 0.5)]
        let now = run(true, whole, fingers: [0.6, 0.5, 0.4])
        check("macOS doesn't see one that starts on the open notch", now.kept == [true, true, true, false])
        check("only its end, with no movement left in it", number(now.end, 124) == 0 && number(now.end, 129) == 0)
        check("fingers to the left turn to the next page, once", now.news == [.fingers, .swipe(.left)], "\(now.news)")
        check("before macOS 27 not even the end", run(false, whole).kept == [true, true, true, true])
        check("up and down stay with macOS", run(true, whole, motion: 2).kept == [false, false, false, false])
        check("so do other gestures", run(true, whole, kind: 8).kept == [false, false, false, false])
        check("the made-up events are like real ones", number(dockEvent(phase: 2, progress: 0.5), 124) == 0.5)
        check("a stray end is left alone", { let r = run(true, [(4, 0.5)]); return r.kept == [false] && number(r.end, 124) == 0.5 && r.news.isEmpty }())
        check("a cancelled one lets go", run(true, [(1, 0), (8, 0), (4, 0.4)]).kept == [true, false, false])
        check("unreadable fingers fall back to macOS's own direction", run(true, whole).news == [.swipe(.left)])
        var alone = SwipeGesture()
        if let other = CGEvent(source: nil) { check("events without fingers pass", alone.receive(type: SwipeGesture.gesture, other).0 == .pass) }
    }

    private static func checkDevices() async {
        print("Batteries of other devices, read only")
        let start = Date(), found = DeviceBatteries.readAccessories(), time = Date().timeIntervalSince(start)
        print("        accessories: \(found.map { "\($0.name) \($0.level)" }.joined(separator: ", ")), read in \(String(format: "%.1f ms", time * 1000))")
        check("reading them doesn't hold up the notch", time < 0.03)
        let reader = DeviceBatteries()
        var shown: [DeviceBattery] = [], answered: Date?
        reader.onChange = { devices in
            shown = devices
            if answered == nil, devices.contains(where: { $0.kind == .phone || $0.kind == .tablet }) { answered = Date() }
        }
        let asked = Date()
        reader.start(devices: true, phones: true)
        for _ in 0..<30 where answered == nil { await nap(0.1) }
        let phones = shown.filter { $0.kind == .phone || $0.kind == .tablet }
        print("        phones nearby: \(phones.isEmpty ? "none" : phones.map { "\($0.name) \($0.level)" }.joined(separator: ", "))\(answered.map { String(format: ", after %.2f s", $0.timeIntervalSince(asked)) } ?? "")")
        reader.start(devices: false, phones: false)
        check("switched off, there are none", shown.isEmpty)
        for _ in 0..<5 {
            reader.stop()
            reader.start(devices: true, phones: true)
        }
        await nap(0.3)
        reader.stop()
        check("opening and closing quickly is fine", true)
    }

    private static func assertions() -> [String] {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let list = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return list[NSNumber(value: getpid())]?.compactMap { $0["AssertType"] as? String } ?? []
    }

    private static func checkSwitches() async {
        print("Keep awake and microphone")
        let awake = KeepAwake()
        awake.set(true)
        check("on, the display stays on", assertions().contains("PreventUserIdleDisplaySleep"), "\(assertions())")
        awake.setLocked(true)
        check("locked, only the Mac stays awake", assertions() == ["PreventUserIdleSystemSleep"], "\(assertions())")
        awake.setLocked(false)
        awake.batteryChanged(percentage: 50, isPluggedIn: false)
        check("a half full battery is no reason to stop", awake.isOn)
        awake.batteryChanged(percentage: 10, isPluggedIn: false)
        check("a nearly empty one is, and nothing is left behind", !awake.isOn && assertions().isEmpty)
        // Muting is left to you: someone may be listening.
        let microphone = Microphone()
        print("        microphone: \(microphone.isMuted.map { $0 ? "muted, can be changed" : "on, can be changed" } ?? "none that can be muted")")
        microphone.restore()
    }

    private static func checkPlayers(_ defaults: UserDefaults, _ screen: NSScreen) async {
        print("The players outside the notch")
        let settings = SettingsStore(defaults: defaults), notch = NotchController(settings: settings), bridge = MediaBridge(library: nil), media = MediaService(settings: settings, notch: notch, bridge: bridge)
        func song(_ isPlaying: Bool) -> MediaSource { MediaSource(id: "check:1", bundleID: "com.apple.Music", name: "Music", isPlaying: isPlaying, title: "First Light", artist: "The Placeholders", duration: 216, elapsed: 61, timestamp: Date().timeIntervalSince1970) }
        // Below the desktop picture, so that nobody sees it.
        let full = FullScreenPlayer(media: media, level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1), activates: false)
        var covered: CGDirectDisplayID?
        full.onChange = { covered = $0 }
        full.open(on: screen)
        check("without music there is no full-screen player", !full.isOpen)
        bridge.onSources?([song(true)], nil)
        full.open(on: screen)
        await nap(0.5)
        let window = NSApp.windows.first { $0.isVisible && $0.frame == screen.frame }
        check("with music it covers the whole display", full.isOpen && window != nil && covered == screen.displayID)
        func press(_ code: UInt16) { if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { window?.keyDown(with: key) } }
        press(124)
        check("the arrow keys skip", media.direction == 1 && full.isOpen)
        press(123)
        check("both ways", media.direction == -1)
        press(53)
        await nap(0.5)
        check("Escape closes it and nothing is left", !full.isOpen && window?.isVisible == false && covered == nil)
        full.open(on: screen)
        media.onPublish = { full.update() }
        bridge.onSources?([], nil)
        await nap(0.5)
        check("so does the end of the music", !full.isOpen)

        // The lock screen's card. This Mac isn't locked, so it never goes into the lock screen's space here.
        let card = LockScreenPlayer(media: media, settings: settings, notch: notch)
        bridge.onSources?([song(true)], nil)
        card.update()
        check("unlocked, there is no card", windows().isEmpty)
        let size = CGSize(width: LockScreenPlayer.card.width + 2 * LockScreenPlayer.margin, height: LockScreenPlayer.card.height + 2 * LockScreenPlayer.margin)
        for (name, frame) in [("this display", screen.frame), ("a small one", CGRect(x: 0, y: 0, width: 1280, height: 800)), ("one above the main one", CGRect(x: -300, y: 1169, width: 2560, height: 1440))] {
            let range = IslandPreferences.Media.heightRange
            let spots = [range.lowerBound, IslandPreferences.Media().lockScreenHeight, range.upperBound].map { CGRect(origin: LockScreenPlayer.origin(in: frame, height: $0, size: size), size: size).insetBy(dx: LockScreenPlayer.margin, dy: LockScreenPlayer.margin) }
            // macOS puts the name and password field in the lowest part of the screen, and the clock at the top.
            let login = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height * 0.1), island = CGRect(x: frame.midX - 320, y: frame.maxY - 190, width: 640, height: 190)
            check("on \(name), it can't reach the password field or the notch", spots.allSatisfy { frame.contains($0) && !$0.intersects(login) && !$0.intersects(island) })
        }
        let panel = OverlayPanel(size: size, level: 0, content: NSHostingView(rootView: LockScreenCard(media: media)), isInteractive: true)
        check("its window can't take the keyboard", !panel.canBecomeKey && !panel.canBecomeMain && !panel.isKeyWindow)

        print("Right-click")
        settings.values.island.isOn = true
        settings.values.island.hidesInFullScreen = false
        notch.actions = { [NSMenuItem(title: "Full Screen Player", action: nil, keyEquivalent: "")] }
        notch.update(isSuspended: false)
        await nap(0.3)
        if let island = windows().first?.contentView as? IslandView, let event = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 320, y: 200), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            island.menu.map { $0.delegate?.menuNeedsUpdate?($0) }
            check("the closed notch has the menu", island.menu?.items.contains { $0.title == "Full Screen Player" } == true)
            island.onClick?()
            await nap(0.6)
            let under = island.hitTest(CGPoint(x: 320, y: 120))
            check("so does the opened one", under !== island && under?.menu(for: event) === island.menu, "\(under.map { String(describing: type(of: $0)).prefix(40) } ?? "nothing")")
        } else { check("the island has a window", false) }
        settings.values.island.isOn = false
        notch.update(isSuspended: false)
        await nap(1)
    }

    private static func checkShortcutsAndSaver() async {
        print("Keyboard shortcuts")
        let system = Hotkeys.system()
        print("        macOS has \(system.count) of its own on. Glance's: \(ShortcutAction.allCases.compactMap { Shortcuts.standard[$0].map(Hotkeys.name) }.joined(separator: " "))")
        check("none of Glance's is one of macOS's", ShortcutAction.allCases.allSatisfy { Shortcuts.standard[$0]?.problem(system: system, others: []) == nil })
        let keys = Hotkeys()
        var pressed: [ShortcutAction] = []
        keys.onPress = { pressed.append($0) }
        keys.update(Shortcuts(), isWanted: true)
        check("all three are taken", keys.count == 3 || NSWorkspace.shared.isVoiceOverEnabled, "\(keys.count)")
        // As if the keys were pressed: the same message macOS sends, only to this app.
        for id in [UInt32(3), 1] {
            var event: EventRef?, key = EventHotKeyID(signature: 0x476C_616E, id: id)
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone), &event)
            if let event {
                SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key)
                SendEventToEventTarget(event, GetEventDispatcherTarget())
                ReleaseEvent(event)
            }
        }
        await nap(0.2)
        check("a press does what it says", pressed == [.muteMicrophone, .openNotch], "\(pressed)")
        keys.isPaused = true
        check("none while one is being typed in Settings", keys.count == 0)
        keys.isPaused = false
        var fewer = Shortcuts()
        fewer[.fullScreen] = nil
        keys.update(fewer, isWanted: true)
        check("one removed is gone", keys.count == 2 || NSWorkspace.shared.isVoiceOverEnabled)
        keys.update(fewer, isWanted: false)
        check("locked or off, there are none", keys.count == 0)

        print("Screen saver")
        let idle = PlayerSaver.idleTime()
        print(String(format: "        last input %.1f s ago", idle))
        check("can tell how long nobody touched the Mac", idle >= 0 && idle < 86_400)
        let before = PlayerSaver.isDisplayHeld(), film = Process()
        film.executableURL = URL(filePath: "/usr/bin/caffeinate")
        film.arguments = ["-d", "-t", "8"]
        try? film.run()
        await nap(0.5)
        let during = PlayerSaver.isDisplayHeld()
        film.terminate()
        film.waitUntilExit()
        await nap(0.3)
        check("stays away while another app keeps the display on, as for a film", during && PlayerSaver.isDisplayHeld() == before, "before \(before), during \(during)")
    }

    private static func windows() -> [NSWindow] { NSApp.windows.filter { $0 is OverlayPanel && $0.isVisible } }

    private static func usage() -> (cpu: Double, wakeups: Int) {
        var info = rusage_info_v4()
        withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        let time = Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9
        return (time, Int(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups))
    }
}
