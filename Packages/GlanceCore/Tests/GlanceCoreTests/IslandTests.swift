import Foundation
import Testing
@testable import GlanceCore

@Suite struct IslandArbiterTests {
    func ready() -> IslandArbiter {
        var a = IslandArbiter()
        a.isEnabled = true
        return a
    }
    let volume = LevelReading(kind: .sound, value: 0.5)
    let charging = IslandNotice(kind: .battery, title: "Charging", symbol: "bolt")
    let lowPower = IslandNotice(kind: .lowPower, title: "Low Power Mode", symbol: "bolt")

    @Test func offMeansNoWindowButFaceUnlockStillShows() {
        var a = IslandArbiter()
        a.show(volume, for: 1, at: 0)
        a.open()
        #expect(a.scene(at: 0) == .hidden)
        a.scan = .looking
        #expect(a.scene(at: 0) == .scan(.looking))
    }

    @Test func faceUnlockBeatsEverythingAndHandsTheNotchBack() {
        var a = ready()
        a.show(volume, for: 5, at: 0)
        a.post(charging, for: 5, at: 0)
        a.scan = .comparing
        #expect(a.scene(at: 1) == .scan(.comparing))
        a.show(volume, for: 5, at: 1)
        #expect(a.scene(at: 1) == .scan(.comparing), "a key press during a scan can't take over")
        a.scan = .hidden
        #expect(a.scene(at: 2) == .level(volume))
    }

    @Test func aScanClosesTheOpenIslandForGood() {
        var a = ready()
        a.open()
        #expect(a.scene(at: 0) == .page(.overview))
        a.scan = .looking
        a.scan = .hidden
        #expect(a.scene(at: 0) == .idle)
    }

    @Test func aLockedMacShowsOnlyFaceUnlock() {
        var a = ready()
        a.isLocked = true
        a.show(volume, for: 5, at: 0)
        a.post(charging, for: 5, at: 0)
        a.open()
        #expect(a.scene(at: 0) == .hidden)
        a.scan = .resting
        #expect(a.scene(at: 0) == .scan(.resting))
        a.scan = .hidden
        a.isLocked = false
        #expect(a.scene(at: 0) == .idle, "nothing from before shows up after unlocking")
    }

    @Test func staysAwayWhileAnotherNotchAppRuns() {
        var a = ready()
        a.isSuspended = true
        a.show(volume, for: 5, at: 0)
        #expect(a.scene(at: 0) == .hidden)
        a.scan = .looking
        #expect(a.scene(at: 0) == .scan(.looking))
    }

    @Test func levelsComeBeforeNoticesAndBothExpire() {
        var a = ready()
        a.post(charging, for: 5, at: 0)
        a.show(volume, for: 1.5, at: 1)
        #expect(a.scene(at: 1) == .level(volume))
        #expect(a.nextChange == 2.5)
        a.advance(to: 2.5)
        #expect(a.scene(at: 2.5) == .notice(charging))
        #expect(a.nextChange == 5)
        a.advance(to: 5)
        #expect(a.scene(at: 5) == .idle)
        #expect(a.nextChange == nil, "nothing to wake up for")
    }

    @Test func anotherPressRestartsTheClock() {
        var a = ready()
        a.show(volume, for: 1, at: 0)
        a.show(LevelReading(kind: .sound, value: 0.6), for: 1, at: 0.9)
        a.advance(to: 1)
        #expect(a.scene(at: 1) == .level(LevelReading(kind: .sound, value: 0.6)))
    }

    @Test func noticesQueueButTheSameKindReplaces() {
        var a = ready()
        a.post(charging, for: 2, at: 0)
        a.post(lowPower, for: 2, at: 0.5)
        var newer = charging
        newer.title = "On Battery"
        a.post(newer, for: 2, at: 1)
        #expect(a.scene(at: 1) == .notice(newer))
        a.advance(to: 3)
        #expect(a.scene(at: 3) == .notice(lowPower))
        #expect(a.nextChange == 5)
        a.advance(to: 5)
        #expect(a.scene(at: 5) == .idle)
    }

    @Test func dismissingShowsTheNextNotice() {
        var a = ready()
        a.post(charging, for: 60, at: 0)
        a.post(lowPower, for: 2, at: 0)
        a.dismissNotice(at: 1)
        #expect(a.scene(at: 1) == .notice(lowPower))
        a.dismissNotice(at: 1.1)
        #expect(a.scene(at: 1.1) == .idle)
    }

    @Test func fullScreenTucksTheNotchAwayButKeysStillAnswer() {
        var a = ready()
        a.open()
        #expect(a.scene(at: 0, isTucked: true) == .hidden)
        a.show(volume, for: 1, at: 0)
        #expect(a.scene(at: 0, isTucked: true) == .level(volume))
    }

    @Test func pagesHaveTwoEndsAndAreRemembered() {
        var a = ready()
        a.showsTimerPage = false
        a.turnPage(by: 1)
        #expect(a.scene(at: 0) == .idle, "nothing to turn while closed")
        a.open()
        a.turnPage(by: 1)
        #expect(a.scene(at: 0) == .page(.controls))
        let wentOn = a.turnPage(by: 1)
        #expect(!wentOn, "the row has an end")
        #expect(a.scene(at: 0) == .page(.controls))
        a.close()
        a.open()
        #expect(a.scene(at: 0) == .page(.controls))
        a.show(volume, for: 1, at: 0)
        #expect(a.scene(at: 0) == .page(.controls), "its sliders show the change themselves")
    }
}

@Suite struct MediaKeyTests {
    func data(_ key: Int, down: Bool = true, again: Bool = false) -> Int { key << 16 | (down ? 0x0A : 0x0B) << 8 | (again ? 1 : 0) }

    @Test func decodesOursAndLeavesTheRest() {
        #expect(MediaKeyPress(subtype: 8, data1: data(0)) == MediaKeyPress(subtype: 8, data1: data(0)))
        let held = MediaKeyPress(subtype: 8, data1: data(3, again: true))
        #expect(held?.key == .brightnessDown && held?.isDown == true && held?.isRepeat == true)
        #expect(MediaKeyPress(subtype: 8, data1: data(7, down: false))?.isDown == false)
        for other in [16, 17, 18, 19, 20, 10, 6] { #expect(MediaKeyPress(subtype: 8, data1: data(other)) == nil) }
        #expect(MediaKeyPress(subtype: 1, data1: data(0)) == nil)
    }

    @Test func modifiersDecideWhoAnswers() {
        #expect(LevelStep.isOurs([]))
        #expect(LevelStep.isOurs([.shift, .option]))
        #expect(LevelStep.isOurs(.shift))
        #expect(!LevelStep.isOurs(.option), "opens System Settings")
        #expect(!LevelStep.isOurs(.command))
        #expect(!LevelStep.isOurs([.command, .shift, .option]))
        #expect(LevelStep.size([.shift, .option]) == 1.0 / 64)
        #expect(LevelStep.size([]) == 1.0 / 16)
    }

    @Test func sixteenPressesCrossTheScale() {
        var level = 0.0
        for _ in 0..<16 { level = LevelStep.move(level, direction: 1, step: LevelStep.full).level }
        #expect(level == 1)
        #expect(LevelStep.move(level, direction: 1, step: LevelStep.full).hitEnd)
        #expect(!LevelStep.move(0.97, direction: 1, step: LevelStep.full).hitEnd)
        for _ in 0..<16 { level = LevelStep.move(level, direction: -1, step: LevelStep.full).level }
        #expect(level == 0)
        #expect(LevelStep.move(0, direction: -1, step: LevelStep.full).hitEnd)
    }

    @Test func anOddLevelSnapsToTheNextMark() {
        #expect(abs(LevelStep.move(0.51, direction: 1, step: LevelStep.full).level - 0.5625) < 1e-9)
        #expect(abs(LevelStep.move(0.51, direction: -1, step: LevelStep.full).level - 0.5) < 1e-9)
        // What CoreAudio gives back is a Float, a hair off the mark.
        #expect(abs(LevelStep.move(Double(Float(0.3125)) - 1e-7, direction: 1, step: LevelStep.full).level - 0.375) < 1e-9)
    }

    @Test func overshootIsARubberBand() {
        var o = Overshoot()
        let pulls = (0..<40).map { o.press(direction: 1, at: Double($0) * 0.03) }
        #expect(pulls[0] > pulls[1] && pulls[1] > pulls[2])
        #expect(pulls.reduce(0, +) <= Overshoot.limit + 0.001)
        #expect(o.press(direction: -1, at: 1.3) == -pulls[0], "the other end starts fresh")
        #expect(o.press(direction: -1, at: 9) == -pulls[0], "and so does a new press later")
    }

    @Test func outputSymbols() {
        #expect(OutputSymbol.name(for: "Sam's AirPods Pro", transport: .bluetooth) == "airpodspro")
        #expect(OutputSymbol.name(for: "AirPods Max", transport: .bluetooth) == "airpodsmax")
        #expect(OutputSymbol.name(for: "MacBook Pro Speakers", transport: .builtIn) == "laptopcomputer")
        #expect(OutputSymbol.name(for: "External Headphones", transport: .builtIn, isHeadphoneJack: true) == "headphones")
        #expect(OutputSymbol.name(for: "LG UltraFine", transport: .display) == "display")
    }

    @Test func mutedReadsAsZeroAndDecibelsTurnRed() {
        let r = LevelReading(kind: .sound, value: 0.5, isMuted: true)
        #expect(r.shown == 0 && r.percentage == 0)
        #expect(LevelReading.decibelHue(0.3) > 0.3)
        #expect(LevelReading.decibelHue(1) == 0)
        #expect(LevelReading.decibelHue(0.7) > LevelReading.decibelHue(0.9))
    }
}

@Suite struct SwipeTests {
    let rules = SwipeTracker.Rules()

    func swipe(_ steps: [(Double, Double)], isOpen: Bool = false, hasNotice: Bool = false, rules: SwipeTracker.Rules = .init()) -> [SwipeTracker.Action] {
        var t = SwipeTracker()
        t.begin()
        return steps.compactMap { t.move(dx: $0.0, dy: $0.1, isOpen: isOpen, hasNotice: hasNotice, rules: rules) }
    }

    @Test func oneActionPerSwipe() {
        #expect(swipe(Array(repeating: (0, 10), count: 20)) == [.open])
        #expect(swipe(Array(repeating: (-10, 0), count: 30), isOpen: true) == [.next])
    }

    @Test func directions() {
        #expect(swipe([(0, 40)]) == [.open])
        #expect(swipe([(0, -40)], isOpen: true) == [.close])
        #expect(swipe([(0, -40)], hasNotice: true) == [.dismiss])
        #expect(swipe([(0, -40)]) == [])
        #expect(swipe([(50, 0)], isOpen: true) == [.previous])
        #expect(swipe([(50, 0)], isOpen: true, rules: .init(isNatural: true)) == [.next])
        #expect(swipe([(50, 0)]) == [], "nothing to turn while closed")
    }

    @Test func sidewaysOnTheClosedNotchSkipsSongs() {
        func skip(_ dx: Double, song: Bool = true, rules: SwipeTracker.Rules = .init()) -> SwipeTracker.Action? {
            var t = SwipeTracker()
            t.begin()
            return t.move(dx: dx, dy: 0, isOpen: false, hasNotice: false, hasSong: song, rules: rules)
        }
        #expect(skip(-50) == .nextSong)
        #expect(skip(50) == .previousSong)
        #expect(skip(-50, song: false) == nil)
        #expect(skip(-50, rules: .init(skips: false)) == nil)
    }

    @Test func onThePlayerTwoFingersChangeTheSongAndNotThePage() {
        func move(_ dx: Double, song: Bool, rules: SwipeTracker.Rules = .init()) -> SwipeTracker.Action? {
            var t = SwipeTracker()
            t.begin()
            return t.move(dx: dx, dy: 0, isOpen: true, hasNotice: false, hasSong: song, rules: rules)
        }
        #expect(move(-50, song: true) == .nextSong)
        #expect(move(50, song: true) == .previousSong)
        #expect(move(-50, song: false) == .next, "other pages still turn")
        #expect(move(-50, song: true, rules: .init(skips: false)) == .next, "without song swipes, two fingers turn pages everywhere")
        #expect(move(-50, song: true, rules: .init(isNatural: true)) == .previousSong)
    }

    @Test func threeFingers() {
        /// Fingers side by side, moving in steps.
        func swipe(_ count: Int, _ dx: Double, _ dy: Double = 0, steps: Int = 10) -> [FingerSwipe.Direction] {
            var f = FingerSwipe()
            return (0...steps).compactMap { i in
                f.move((0..<count).map { (0.4 + Double($0) * 0.1 + dx * Double(i) / Double(steps), 0.5 + dy * Double(i) / Double(steps)) })
            }
        }
        #expect(swipe(3, -0.3) == [.left], "once per swipe")
        #expect(swipe(3, 0.3) == [.right])
        #expect(swipe(4, 0.3) == [.right])
        #expect(swipe(2, -0.3) == [], "two fingers scroll")
        #expect(swipe(3, -0.04) == [], "resting fingers move a little")
        #expect(swipe(3, 0.1, 0.3) == [], "up is Mission Control")
    }

    @Test func fingersLandAndLiftOneByOne() {
        var f = FingerSwipe()
        #expect(f.move([(0.2, 0.5)]) == nil)
        #expect(f.move([(0.2, 0.5), (0.4, 0.5)]) == nil)
        #expect(f.move([(0.2, 0.5), (0.4, 0.5), (0.9, 0.5)]) == nil, "the third finger lands far away")
        #expect(f.move([(0.1, 0.5), (0.3, 0.5), (0.8, 0.5)]) == .left)
        #expect(f.move([(0.1, 0.5), (0.3, 0.5)]) == nil)
        #expect(f.move([(0.1, 0.5), (0.3, 0.5), (0.8, 0.5)]) == nil)
        #expect(f.move([(0.3, 0.5), (0.5, 0.5), (1.0, 0.5)]) == nil, "still the same touch")
        #expect(f.move([]) == nil)
        #expect(f.move([(0.1, 0.5), (0.3, 0.5), (0.5, 0.5)]) == nil)
        #expect(f.move([(0.3, 0.5), (0.5, 0.5), (0.7, 0.5)]) == .right)
    }

    @Test func smallAndSlantedMovementsDoNothingWrong() {
        #expect(swipe([(0, 10), (0, 10)]) == [])
        #expect(swipe([(20, 30)], isOpen: true) == [], "mostly down on an open island")
        #expect(swipe([(12, 30)]) == [.open])
    }

    @Test func switchedOffGesturesStayOff() {
        #expect(swipe([(0, 60)], rules: .init(opens: false)) == [])
        #expect(swipe([(-60, 0)], isOpen: true, rules: .init(cycles: false)) == [])
        #expect(swipe([(0, -60)], hasNotice: true, rules: .init(dismisses: false)) == [])
    }

    @Test func nothingCountsBeforeASwipeBegins() {
        var t = SwipeTracker()
        #expect(t.move(dx: 0, dy: 100, isOpen: false, hasNotice: false, rules: rules) == nil)
        t.begin()
        _ = t.move(dx: 0, dy: 13, isOpen: false, hasNotice: false, rules: rules)
        #expect(t.pull(isOpen: false, rules: rules) == 0.5)
    }
}

@Suite struct BatteryWatchTests {
    func state(_ p: Int, plugged: Bool = false) -> BatteryWatch.State { .init(percentage: p, isPluggedIn: plugged, isCharging: plugged) }

    @Test func startingUpIsNotNews() {
        var w = BatteryWatch()
        #expect(w.update(state(50, plugged: true), threshold: 20) == nil)
        var low = BatteryWatch()
        #expect(low.update(state(10), threshold: 20) == nil)
        #expect(low.update(state(9), threshold: 20) == nil, "already low when Glance started")
    }

    @Test func pluggingInAndOut() {
        var w = BatteryWatch()
        _ = w.update(state(50), threshold: 20)
        #expect(w.update(state(50, plugged: true), threshold: 20)?.title == "Charging")
        #expect(w.update(state(51, plugged: true), threshold: 20) == nil)
        #expect(w.update(state(51), threshold: 20)?.title == "On Battery")
        #expect(w.update(state(99, plugged: true), threshold: 20) != nil)
        #expect(w.update(state(100, plugged: true), threshold: 20)?.title == "Charged")
    }

    @Test func warnsOncePerDischarge() {
        var w = BatteryWatch()
        _ = w.update(state(22), threshold: 20)
        #expect(w.update(state(20), threshold: 20)?.title == "Low Battery")
        #expect(w.update(state(19), threshold: 20) == nil)
        #expect(w.update(state(21), threshold: 20) == nil)
        #expect(w.update(state(20), threshold: 20) == nil, "hovering around the mark isn't news")
        _ = w.update(state(40, plugged: true), threshold: 20)
        _ = w.update(state(40), threshold: 20)
        #expect(w.update(state(20), threshold: 20)?.title == "Low Battery")
    }
}

@Suite struct IslandPreferencesTests {
    @Test func offByDefaultAndRoundTrips() throws {
        #expect(!Preferences().island.isOn)
        var p = Preferences()
        p.island.isOn = true
        p.island.sound.style = .decibel
        p.island[.display].speed = .instant
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(p)) == p)
        #expect(p.island.display.speed == .instant)
    }

    @Test func oneBadFieldCostsOnlyItself() throws {
        let json = #"{"island": {"isOn": true, "displays": "moon", "hoverDelay": 99, "sound": {"duration": -3, "style": 7, "showsPercentage": true}, "battery": 5}}"#
        let p = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8)).island
        #expect(p.isOn)
        #expect(p.displays == .main)
        #expect(p.hoverDelay == 1)
        #expect(p.sound.duration == 0.5 && p.sound.style == .white && p.sound.showsPercentage)
        #expect(p.battery == IslandPreferences.Battery())
    }
}
