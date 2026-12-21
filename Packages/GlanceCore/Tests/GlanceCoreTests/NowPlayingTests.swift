import Foundation
import Testing
@testable import GlanceCore

private func source(_ id: String, playing: Bool = false, title: String = "Song", artwork: String? = nil) -> MediaSource {
    MediaSource(id: id, bundleID: "app.\(id)", name: id, isPlaying: playing, title: title, artist: "Artist", duration: 200, artwork: artwork)
}

@Suite struct MediaPickerTests {
    @Test func whateverStartsLastWins() {
        var p = MediaPicker()
        p.update([source("a", playing: true), source("b")], active: "a", at: 0)
        #expect(p.current?.id == "a")
        p.update([source("a", playing: true), source("b", playing: true)], active: "b", at: 10)
        #expect(p.current?.id == "b")
        p.update([source("a", playing: true), source("b")], active: "b", at: 20)
        #expect(p.current?.id == "a", "b stopped, and a still plays")
    }

    @Test func theDefaultComesBackWhenNothingPlays() {
        var p = MediaPicker(defaultSource: "app.music")
        p.update([source("music"), source("web")], active: "web", at: 0)
        #expect(p.current?.id == "music")
        p.update([source("music"), source("web", playing: true)], active: "web", at: 5)
        #expect(p.current?.id == "web", "a default never hides what starts playing")
        p.update([source("music"), source("web")], active: "web", at: 9)
        #expect(p.current?.id == "music")
    }

    @Test func withoutADefaultItStaysWithTheLastOne() {
        var p = MediaPicker()
        p.update([source("a"), source("b", playing: true)], active: "b", at: 0)
        p.update([source("a"), source("b")], active: "b", at: 5)
        #expect(p.current?.id == "b")
        p.update([source("a")], active: "a", at: 6)
        #expect(p.current?.id == "a", "b quit")
        p.update([], active: nil, at: 7)
        #expect(p.current == nil)
    }

    @Test func atLaunchTheActiveOneCountsAsLatest() {
        var p = MediaPicker(defaultSource: "app.a")
        p.update([source("a", playing: true), source("b", playing: true)], active: "b", at: 0)
        #expect(p.current?.id == "b")
    }

    @Test func choosingByHandHoldsUntilSomethingStarts() {
        var p = MediaPicker()
        p.update([source("a", playing: true), source("b"), source("c")], active: "a", at: 0)
        p.choose("b")
        #expect(p.current?.id == "b")
        p.update([source("a", playing: true, title: "Next"), source("b"), source("c")], active: "a", at: 5)
        #expect(p.current?.id == "b", "a new song isn't a new start")
        p.update([source("a", playing: true), source("b"), source("c", playing: true)], active: "c", at: 9)
        #expect(p.current?.id == "c")
        p.choose("gone")
        #expect(p.current?.id == "c")
    }

    @Test func sourcesWithoutASongDontCount() {
        var p = MediaPicker()
        var empty = source("a", playing: true)
        empty.title = ""
        empty.artist = ""
        p.update([empty], active: "a", at: 0)
        #expect(p.current == nil)
    }

    @Test func staysFreshForAWhileAfterAPause() {
        var p = MediaPicker()
        p.update([source("a")], active: "a", at: 0)
        #expect(!p.isFresh(at: 0), "paused since before Glance started")
        p.update([source("a", playing: true)], active: "a", at: 10)
        #expect(p.isFresh(at: 9999))
        p.update([source("a")], active: "a", at: 20)
        #expect(p.isFresh(at: 60))
        #expect(!p.isFresh(at: 400))
    }
}

@Suite struct MediaSourceTests {
    @Test func positionMovesOnlyWhilePlayingAndStopsAtTheEnd() {
        var s = source("a", playing: true)
        (s.elapsed, s.timestamp, s.rate) = (10, 100, 1)
        #expect(s.position(at: 130) == 40)
        #expect(s.position(at: 9999) == 200)
        s.rate = 2
        #expect(s.position(at: 110) == 30)
        s.isPlaying = false
        #expect(s.position(at: 130) == 10)
        (s.isPlaying, s.duration) = (true, 0)
        #expect(s.isEndless && s.position(at: 9999) > 200)
    }

    @Test func clocks() {
        #expect(MediaSource.clock(0) == "0:00")
        #expect(MediaSource.clock(187.9) == "3:07")
        #expect(MediaSource.clock(3765) == "1:02:45")
        #expect(MediaSource.clock(-5) == "0:00" && MediaSource.clock(.infinity) == "0:00")
    }

    @Test func readsWhatTheHelperSendsAndForgivesGaps() throws {
        let full = #"{"id":"x:1","bundleID":"com.x","name":"X","isPlaying":true,"title":"T","artist":"A","album":"B","duration":216.5,"elapsedTime":12,"timestamp":100,"playbackRate":1,"isExplicit":true,"shuffles":false,"artwork":"ab"}"#
        let s = try JSONDecoder().decode(MediaSource.self, from: Data(full.utf8))
        #expect(s.accepts(.next), "an app that doesn't say gets the benefit of the doubt")
        let some = try JSONDecoder().decode(MediaSource.self, from: Data(#"{"id":"x:1","commands":[0,1,2,24]}"#.utf8))
        #expect(some.accepts(.seek) && !some.accepts(.next))
        #expect(s.elapsed == 12 && s.rate == 1 && s.isExplicit && s.shuffles == false && s.artwork == "ab")
        let bare = try JSONDecoder().decode(MediaSource.self, from: Data(#"{"id":"x:1","duration":"long","title":7}"#.utf8))
        #expect(bare.duration == 0 && bare.title == "" && !bare.hasContent)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(MediaSource.self, from: Data("{}".utf8)) }
    }
}

@Suite struct IslandMediaTests {
    func ready() -> IslandArbiter {
        var a = IslandArbiter()
        a.isEnabled = true
        return a
    }
    func glance(_ title: String = "Song", playing: Bool = true) -> MediaGlance { MediaGlance(source("a", playing: playing, title: title)) }

    func play(_ a: inout IslandArbiter, _ g: MediaGlance?, at now: TimeInterval, opensFirst: Bool = true, beside: Bool = true, peeks: TimeInterval? = 2) {
        a.update(media: g, opensFirst: opensFirst, showsBesideNotch: beside, lingers: 3, peeks: peeks, at: now)
    }

    @Test func thePlayerIsInTheMiddleAndOpensFirst() {
        var a = ready()
        a.showsTimerPage = false
        #expect(a.pages == [.overview, .controls])
        play(&a, glance(), at: 0)
        #expect(a.pages == [.overview, .nowPlaying, .controls])
        a.open()
        #expect(a.openPage == .nowPlaying)
        a.turnPage(by: -1)
        #expect(a.openPage == .overview, "date and battery on the left")
        let wentOn = a.turnPage(by: -1)
        #expect(!wentOn, "that was the end")
        a.turnPage(by: 1)
        a.turnPage(by: 1)
        #expect(a.openPage == .controls, "levels on the right")
        a.close()
        a.open()
        #expect(a.openPage == .nowPlaying, "with music it always opens on the player")
    }

    @Test func oldPausedMusicStaysReachableButDoesntOpenFirst() {
        var a = ready()
        play(&a, glance(playing: false), at: 0, opensFirst: false)
        #expect(a.scene(at: 0) == .idle)
        a.open()
        #expect(a.openPage == .overview)
        a.turnPage(by: 1)
        #expect(a.openPage == .nowPlaying)
    }

    @Test func thePlayerPageGoesWithTheMusic() {
        var a = ready()
        a.showsTimerPage = false
        play(&a, glance(), at: 0)
        a.open()
        play(&a, nil, at: 1)
        #expect(a.openPage == .overview)
        #expect(a.pages == [.overview, .controls])
    }

    @Test func aNewSongPeeksThenSitsBesideTheNotch() {
        var a = ready()
        play(&a, glance("One"), at: 0)
        #expect(a.scene(at: 0) == .peek(glance("One")))
        #expect(a.nextChange == 2)
        a.advance(to: 2)
        #expect(a.scene(at: 2) == .media(glance("One")))
        #expect(a.nextChange == nil, "a song that plays on needs no timer")
        play(&a, glance("One"), at: 5)
        #expect(a.scene(at: 5) == .media(glance("One")), "the same song again isn't news")
        play(&a, glance("Two"), at: 6)
        #expect(a.scene(at: 6) == .peek(glance("Two")))
    }

    @Test func aPausedSongLingersThenLeaves() {
        var a = ready()
        play(&a, glance(), at: 0, peeks: nil)
        play(&a, glance(playing: false), at: 10, peeks: nil)
        #expect(a.scene(at: 10) == .media(glance(playing: false)))
        #expect(a.nextChange == 13)
        a.advance(to: 13)
        #expect(a.scene(at: 13) == .idle)
        #expect(a.nextChange == nil)
        play(&a, glance(), at: 20, peeks: nil)
        #expect(a.scene(at: 20) == .media(glance()))
    }

    @Test func levelsNoticesAndFaceUnlockComeFirst() {
        var a = ready()
        play(&a, glance(), at: 0)
        let volume = LevelReading(kind: .sound, value: 0.5)
        a.show(volume, for: 1, at: 0)
        #expect(a.scene(at: 0) == .level(volume))
        a.advance(to: 3)
        #expect(a.scene(at: 3) == .media(glance()))
        a.scan = .looking
        #expect(a.scene(at: 3) == .scan(.looking))
        a.scan = .hidden
        a.isLocked = true
        a.clear()
        #expect(a.scene(at: 3) == .hidden)
        a.isLocked = false
        #expect(a.scene(at: 3) == .media(glance()), "the music is still there after unlocking")
    }

    @Test func swipedAwayUntilTheNextSong() {
        var a = ready()
        play(&a, glance("One"), at: 0, peeks: nil)
        a.dismissNotice(at: 1)
        #expect(a.scene(at: 1) == .idle)
        play(&a, glance("One"), at: 2, peeks: nil)
        #expect(a.scene(at: 2) == .idle)
        play(&a, glance("Two"), at: 3, peeks: nil)
        #expect(a.scene(at: 3) == .media(glance("Two")))
    }

    @Test func notShownBesideTheNotchIfUnwanted() {
        var a = ready()
        play(&a, glance(), at: 0, beside: false, peeks: nil)
        #expect(a.scene(at: 0) == .idle)
        a.open()
        #expect(a.openPage == .nowPlaying)
    }
}
