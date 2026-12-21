// Checks the parts of the island that only show in a running app: where clicks go, what
// a hang at the lock screen leads to, what happens without permission, and what
// waiting costs. Reads the Mac's levels and changes none. Run by scripts/island-check.sh.
import AppKit
import GlanceCore
import os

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
        let before = usage()
        await nap(20)
        let after = usage()
        print(String(format: "        20 s: %.4f%% of one core, %d wakeups", (after.cpu - before.cpu) / 20 * 100, after.wakeups - before.wakeups))
        check("costs nothing worth mentioning", (after.cpu - before.cpu) / 20 < 0.001)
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
