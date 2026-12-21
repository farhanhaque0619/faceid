// Runs the real media service against two silent stand-in players: noticing what plays,
// the default source, commands, covers, and a helper that dies. Shows nothing and plays
// nothing. Started by scripts/media-check.sh, which also starts the players.
import AppKit
import GlanceCore

@main
enum MediaCheck {
    private static var failures = 0
    private static let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
    private static let library = folder.appending(path: "libGlanceMedia.dylib")

    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            await run()
            print(failures == 0 ? "All media checks passed" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
        NSApplication.shared.run()
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        if !passed { failures += 1 }
        print("  \(passed ? "ok   " : "FAIL ") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    /// Waits for something to become true, for a limited time.
    private static func until(_ limit: Double = 4, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private static func order(_ player: String, _ order: String) {
        DistributedNotificationCenter.default().postNotificationName(.init("dev.glance.standin.Player \(player)"), object: nil, userInfo: ["order": order], deliverImmediately: true)
    }

    private static func log(_ player: String) -> [String] {
        ((try? String(contentsOf: folder.appending(path: "Player \(player).log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private static func helpers() -> [pid_t] {
        let find = Process(), pipe = Pipe()
        find.executableURL = URL(filePath: "/usr/bin/pgrep")
        find.arguments = ["-P", String(getpid()), "perl"]
        find.standardOutput = pipe
        try? find.run()
        find.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }
    }

    private static func run() async {
        guard let defaults = UserDefaults(suiteName: folder.appending(path: "preferences").path) else { return }
        let settings = SettingsStore(defaults: defaults), notch = NotchController(settings: settings)
        let bridge = MediaBridge(library: library, defaults: defaults), media = MediaService(settings: settings, notch: notch, bridge: bridge)
        // Sees which app macOS considers active.
        let observer = MediaBridge(library: library, defaults: UserDefaults(suiteName: folder.appending(path: "observer").path) ?? .standard)
        var active = ""
        observer.onSources = { _, id in active = id ?? "" }
        observer.start()
        media.update(wanted: true)
        func shows(_ player: String, playing: Bool? = nil, title: String? = nil) -> Bool {
            guard let now = media.current, now.bundleID == "dev.glance.standin.\(player)" else { return false }
            return (playing == nil || now.isPlaying == playing) && (title == nil || now.title == title)
        }

        print("Noticing")
        check("finds both players", await until { Set(media.sources.map(\.bundleID)).isSuperset(of: ["dev.glance.standin.A", "dev.glance.standin.B"]) }, media.sources.map(\.name).joined(separator: ", "))
        order("A", "play")
        check("A starts and shows", await until { shows("A", playing: true) })
        let start = Date()
        order("B", "play")
        check("B starts and takes over", await until { shows("B", playing: true) }, String(format: "%.2f s", Date().timeIntervalSince(start)))
        check("with its cover", await until { media.cover != nil && media.cover?.name == media.current?.artwork })
        order("B", "pause")
        check("B stops, back to A, which still plays", await until { shows("A", playing: true) })
        check("the position moves by itself", media.current.map { $0.position(at: Date().timeIntervalSince1970 + 5) - $0.position(at: Date().timeIntervalSince1970) > 4.9 } ?? false)

        print("Default source")
        media.makeDefault("dev.glance.standin.B")
        check("choosing B shows it", await until { shows("B") })
        order("A", "pause")
        _ = await until(1) { media.sources.allSatisfy { !$0.isPlaying || !$0.bundleID.contains("standin") } }
        order("A", "play")
        check("A starts again and shows, default or not", await until { shows("A", playing: true) })
        order("A", "pause")
        check("A stops, back to the default", await until { shows("B") })

        print("Commands")
        check("macOS has the other player in front", await until { active.contains("standin.A") }, active)
        var before = (log("A").count, log("B").count)
        media.send(.next)
        check("next reaches the player that is shown", await until { log("B").count > before.1 && shows("B", title: "A Rather Long Title That Will Not Fit Beside Any Notch") })
        check("and not the one in front", log("A").count == before.0)
        check("macOS has its own choice back", await until { active.contains("standin.A") }, active)
        media.seek(to: 90)
        check("seeking", await until { log("B").contains("seek to 90") && abs((media.current?.elapsed ?? 0) - 90) < 2 })
        check("knows what the player accepts", media.canShuffle && media.current?.accepts(.next) == true && media.current?.accepts(.toggleShuffle) == false)
        media.toggleShuffle()
        check("shuffle", await until { log("B").contains("shuffle") })
        media.send(.toggle)
        check("play", await until { shows("B", playing: true) })
        before = (log("A").count, log("B").count)
        for command in [MediaCommand.next, .previous, .next] { media.send(command) }
        check("three quick ones all arrive, in order", await until { log("B").suffix(3) == ["next", "previous", "next"] }, log("B").suffix(3).joined(separator: " "))
        media.send(.toggle)
        check("pause", await until { shows("B", playing: false) })

        print("A helper that is killed")
        order("A", "play")
        _ = await until { active.contains("standin.A") }
        order("A", "pause")
        _ = await until { shows("B") }
        order("B", "slow")
        let mine = Set(helpers())
        media.send(.next)
        let isOverriding = await until(2) { defaults.string(forKey: "mediaOverride") != nil }
        check("Glance knows when another app was made the active one", isOverriding)
        // The helper of the service, not the observer's.
        let victim = mine.first { pid in lineage(pid) == 1 }
        if let victim { kill(victim, SIGKILL) }
        check("nothing shows while it is gone", await until(1) { media.current == nil })
        order("B", "quick")
        check("it comes back by itself", await until(6) { !media.sources.isEmpty })
        check("and the leftover is cleared", await until { defaults.string(forKey: "mediaOverride") == nil })
        order("A", "play")
        check("macOS switches players as before", await until { active.contains("standin.A") }, active)
        order("A", "pause")
        order("B", "play")
        check("in both directions", await until { active.contains("standin.B") }, active)

        print("Cost while something plays")
        order("B", "play")
        _ = await until { shows("B", playing: true) }
        let running = helpers(), helperBefore = running.map(cpu).reduce(0, +), mineBefore = cpu(getpid())
        try? await Task.sleep(for: .seconds(15))
        let helperCost = (running.map(cpu).reduce(0, +) - helperBefore) / 15 * 100 / Double(max(1, running.count)), cost = (cpu(getpid()) - mineBefore) / 15 * 100
        print(String(format: "        helper %.3f%% of one core and %.1f MB, Glance's side %.3f%%", helperCost, memory(running.first ?? 0), cost))
        check("costs next to nothing", helperCost < 0.5 && cost < 0.5)

        print("Ending")
        media.update(wanted: false)
        observer.stop()
        check("no helper stays behind", await until { helpers().isEmpty })
        check("nothing shows", media.current == nil)
        for player in ["A", "B"] { order(player, "quit") }
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// 0 for the first helper that was started, which is the observer's, 1 for the second.
    private static func lineage(_ pid: pid_t) -> Int { helpers().sorted().firstIndex(of: pid) ?? -1 }

    private static func usage(_ pid: pid_t) -> rusage_info_v4 {
        var info = rusage_info_v4()
        withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
        return info
    }

    private static func cpu(_ pid: pid_t) -> Double {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        let info = usage(pid)
        return Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9
    }

    private static func memory(_ pid: pid_t) -> Double { Double(usage(pid).ri_phys_footprint) / 1_048_576 }
}
