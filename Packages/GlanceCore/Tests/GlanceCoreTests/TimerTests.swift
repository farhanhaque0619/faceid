import Foundation
@testable import GlanceCore
import Testing

@Suite struct CountdownTimerTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func later(_ s: TimeInterval) -> Date { now.addingTimeInterval(s) }

    @Test func countsDown() {
        var t = CountdownTimer(minutes: 5, at: now)
        #expect(CountdownTimer.text(t.left(at: now)) == "5:00")
        #expect(CountdownTimer.text(t.left(at: later(0.5))) == "5:00")
        #expect(CountdownTimer.text(t.left(at: later(1))) == "4:59")
        #expect(t.fraction(at: later(150)) == 0.5)
        let steps = [299.0, 300, 301].map { t.advance(to: later($0)) }
        #expect(steps == [false, true, false], "ends once")
        #expect(t.isFinished)
        #expect(CountdownTimer.text(0) == "0:00")
    }

    @Test func pausing() {
        var t = CountdownTimer(minutes: 10, at: now)
        t.toggle(at: later(60))
        #expect(t.left(at: later(5000)) == 540 && t.end == nil)
        let ended = t.advance(to: later(5000))
        #expect(!ended)
        t.toggle(at: later(5000))
        #expect(t.end == later(5540))
    }

    @Test func addingTime() {
        var t = CountdownTimer(minutes: 1, at: now)
        t.add(minutes: 5, at: later(30))
        #expect(t.left(at: later(30)) == 330 && t.fraction(at: later(30)) == 1)
        t.toggle(at: later(30))
        t.add(minutes: 1, at: later(40))
        #expect(t.left(at: later(99)) == 390)
        t.add(minutes: 5000, at: later(40))
        #expect(t.left(at: later(99)) == 36000)
    }

    @Test func sleepAndRestart() throws {
        let t = CountdownTimer(minutes: 25, at: now)
        var back = try JSONDecoder().decode(CountdownTimer.self, from: JSONEncoder().encode(t))
        #expect(back == t)
        let ended = back.advance(to: later(25 * 60 + 300))
        #expect(ended && !back.isStale(at: later(25 * 60 + 300)))
        #expect(back.isStale(at: later(25 * 60 + 601)), "nobody wants yesterday's alarm")
        var p = Preferences()
        p.timer = t
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(p)).timer == t)
        #expect(try JSONDecoder().decode(Preferences.self, from: Data(#"{"timer":{"length":"x"},"haptics":false}"#.utf8)).timer == nil)
    }

    @Test func names() {
        #expect(CountdownTimer.name(300) == "5 min")
        #expect(CountdownTimer.name(3600) == "1 hr")
        #expect(CountdownTimer.name(4500) == "1 hr 15 min")
        #expect(CountdownTimer(minutes: 0, at: now).length == 60)
    }
}

@Suite struct TimerInTheIslandTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func arbiter() -> IslandArbiter {
        var a = IslandArbiter()
        a.isEnabled = true
        return a
    }
    var song: MediaGlance { MediaGlance(MediaSource(id: "a", bundleID: "a", name: "A", isPlaying: true, title: "T", artist: "B", duration: 100, elapsed: 0, timestamp: 0)) }

    @Test func besideTheNotch() {
        var a = arbiter()
        let t = CountdownTimer(minutes: 5, at: now)
        a.timer = t
        #expect(a.scene(at: 0) == .timer(t))
        a.update(media: song, opensFirst: true, showsBesideNotch: true, lingers: 3, peeks: nil, at: 0)
        #expect(a.scene(at: 0) == .media(song, timer: t))
        #expect(a.scene(at: 0, isTucked: true) == .hidden)
    }

    @Test func theAlarmShowsEvenInFullScreenAndWaitsBehindTheLockScreen() {
        var a = arbiter(), t = CountdownTimer(minutes: 5, at: now)
        _ = t.advance(to: now.addingTimeInterval(300))
        a.timer = t
        a.post(IslandNotice(kind: .battery, title: "x", symbol: "y"), for: 5, at: 0)
        guard case .notice(let notice) = a.scene(at: 0, isTucked: true) else { return #expect(Bool(false)) }
        #expect(notice.kind == .timer && notice.detail == "5 min")
        a.isLocked = true
        #expect(a.scene(at: 0) == .hidden)
        a.scan = .looking
        #expect(a.scene(at: 0) == .scan(.looking), "face unlock comes first")
        a.scan = .hidden
        a.isLocked = false
        a.open()
        #expect(a.scene(at: 6) == .page(.timer), "the page says it from here on")
    }

    @Test func whichPageOpens() {
        var a = arbiter()
        #expect(a.pages == [.overview, .controls, .timer])
        a.open()
        #expect(a.openPage == .overview)
        a.close()
        a.timer = CountdownTimer(minutes: 5, at: now)
        a.open()
        #expect(a.openPage == .timer)
        a.close()
        a.update(media: song, opensFirst: true, showsBesideNotch: true, lingers: 3, peeks: nil, at: 0)
        a.open()
        #expect(a.openPage == .nowPlaying)
        a.showsTimerPage = false
        #expect(a.pages.contains(.timer), "a running timer keeps its page")
        a.timer = nil
        #expect(a.pages == [.overview, .nowPlaying, .controls])
    }
}

@Suite struct DeviceWatchTests {
    func device(_ id: String, _ level: Int, charging: Bool = false) -> DeviceBattery { DeviceBattery(id: id, name: id, kind: .mouse, symbol: "s", percentage: level, isCharging: charging) }

    @Test func warnsOncePerDevice() {
        var w = DeviceWatch()
        #expect(w.update([device("Mouse", 50)], threshold: 20) == nil)
        #expect(w.update([device("Mouse", 20)], threshold: 20)?.title == "Mouse Low")
        #expect(w.update([device("Mouse", 18)], threshold: 20) == nil)
        #expect(w.update([device("Mouse", 19, charging: true)], threshold: 20) == nil)
        #expect(w.update([device("Mouse", 19)], threshold: 20) != nil, "charged a little and low again")
        #expect(w.update([], threshold: 20) == nil)
        #expect(w.update([device("Mouse", 17)], threshold: 20) == nil, "gone for a moment isn't charged")
    }

    @Test func startingUpIsNotNewsButANewDeviceIs() {
        var w = DeviceWatch()
        #expect(w.update([], threshold: 20) == nil)
        #expect(w.update([device("Mouse", 9)], threshold: 20) == nil)
        #expect(w.update([device("Mouse", 9), device("AirPods", 11)], threshold: 20)?.title == "AirPods Low")
        var two = DeviceWatch()
        _ = two.update([device("x", 80)], threshold: 20)
        let both = two.update([device("a", 15), device("b", 8)], threshold: 20)
        #expect(both?.title == "2 Devices Low" && both?.detail == "8%")
    }

    @Test func connecting() {
        #expect(DeviceWatch.connected("Sam\u{2019}s AirPods Pro", symbol: "airpodspro", battery: device("x", 85)) == IslandNotice(kind: .connection, title: "AirPods", detail: "85%", symbol: "airpodspro", tint: .green))
        #expect(DeviceWatch.connected("ACME One", symbol: "headphones", battery: nil).detail == nil)
        #expect(DeviceWatch.connected("x", symbol: "s", battery: device("x", 20)).tint == .red)
    }

    @Test func whichHeadphonesHaveAModel() {
        func model(_ name: String) -> IslandNotice.Model? { IslandNotice.Model(name: name, symbol: OutputSymbol.name(for: name, transport: .bluetooth)) }
        #expect(["Sam\u{2019}s AirPods", "AirPods Pro", "AirPods Max", "Sam\u{2019}s Beats Studio Pro", "Beats Studio\u{00B3}", "Beats Solo 4"].map(model) == [.airPods, .airPodsPro, .airPodsMax, .beatsStudio, .beatsStudio, .beatsStudio])
        #expect(["Beats Studio Buds +", "Beats Fit Pro", "ACME One"].map(model) == [nil, nil, nil])
    }

    @Test func oneRuleForAllBatteryColors() {
        let tints = [100, 60, 59, 21, 20, 1].map(IslandNotice.Tint.battery)
        #expect(tints == [.green, .green, .yellow, .yellow, .red, .red])
    }
}

@Suite struct PlayerOptionTests {
    @Test func repeatGoesRound() {
        #expect([1, 3, 2].map(PlayerOption.nextRepeat) == [3, 2, 1])
        #expect(["true", "false", "all", "one", "off", "", "maybe"].map(PlayerOption.State.init(script:)) == [.on, .off, .on, .one, .off, nil, nil])
        #expect(PlayerOption.repeats.symbol(.one) == "repeat.1" && PlayerOption.favorite.symbol(.on) == "heart.fill")
        #expect(IslandPreferences().media.leftButton == .shuffle && IslandPreferences().media.bar == .white)
    }
}

@Suite struct UpdateMomentTests {
    func good(locked: Bool = false, session: Bool = true, busy: Bool = false, unlocked: Bool = false, waited: TimeInterval = 0) -> Bool {
        UpdateMoment.isGood(isLocked: locked, hasSession: session, isBusy: busy, hasJustUnlocked: unlocked, waited: waited)
    }

    @Test func neverCostsFaceUnlockByItself() {
        #expect(!good(), "a session is open")
        #expect(good(session: false))
        #expect(!good(locked: true, session: false), "never at the lock screen")
        #expect(!good(session: false, busy: true))
        #expect(!good(unlocked: true, waited: 3600))
        #expect(good(unlocked: true, waited: 90_000))
        #expect(!good(waited: 90_000), "only when someone is there")
        #expect(!Preferences().updatesAutomatically)
    }
}
