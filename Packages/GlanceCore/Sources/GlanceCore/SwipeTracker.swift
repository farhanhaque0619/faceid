import Foundation

/// Turns two-finger movement on the trackpad into at most one action per swipe.
public struct SwipeTracker: Sendable {
    public enum Action: Sendable, Equatable { case open, close, dismiss, next, previous, nextSong, previousSong }

    public struct Rules: Sendable, Equatable {
        public var opens = true, cycles = true, dismisses = true, skips = true
        /// Fingers push the content instead of the view, as with "natural" scrolling.
        public var isNatural = false
        public init(opens: Bool = true, cycles: Bool = true, dismisses: Bool = true, skips: Bool = true, isNatural: Bool = false) {
            self.opens = opens
            self.cycles = cycles
            self.dismisses = dismisses
            self.skips = skips
            self.isNatural = isNatural
        }
    }

    /// Points of movement that make a swipe. Sideways needs a bit more, so a slightly
    /// slanted swipe down isn't taken for a change of page.
    static let vertical = 26.0, horizontal = 36.0

    private var x = 0.0, y = 0.0
    private var isDone = true

    public init() {}

    public mutating func begin() {
        x = 0
        y = 0
        isDone = false
    }

    public mutating func end() { isDone = true }

    /// `dx` and `dy` follow the fingers: right and down are positive. With `hasSong`,
    /// sideways changes the song; otherwise it turns the opened island's page.
    public mutating func move(dx: Double, dy: Double, isOpen: Bool, hasNotice: Bool, hasSong: Bool = false, rules: Rules) -> Action? {
        guard !isDone else { return nil }
        x += dx
        y += dy
        let action: Action? = if abs(y) > abs(x) {
            if y > Self.vertical { isOpen || !rules.opens ? nil : .open }
            else if y < -Self.vertical { isOpen ? (rules.opens ? .close : nil) : hasNotice && rules.dismisses ? .dismiss : nil }
            else { nil }
        } else if abs(x) > Self.horizontal {
            if hasSong, rules.skips { (x < 0) != rules.isNatural ? .nextSong : .previousSong }
            else if isOpen, rules.cycles { (x < 0) != rules.isNatural ? .next : .previous }
            else { nil }
        } else { nil }
        if action != nil { isDone = true }
        return action
    }

    /// 0 to 1: how far a pull down on the closed island has come, so it can give a little
    /// before it opens.
    public func pull(isOpen: Bool, rules: Rules) -> Double {
        guard !isDone, !isOpen, rules.opens, abs(y) > abs(x) else { return 0 }
        return min(max(y / Self.vertical, 0), 1)
    }
}

/// Finds a sideways swipe with three or more fingers in the positions of the fingers.
public struct FingerSwipe: Sendable {
    public enum Direction: Sendable, Equatable { case left, right }

    /// How far the fingers have to go, as a part of the trackpad's width.
    static let distance = 0.07
    private var start: (x: Double, y: Double, count: Int)?
    private var isDone = false

    public init() {}

    /// `fingers` are the ones that touch the trackpad now, from 0 to 1 in both directions.
    /// Answers once per swipe; all fingers have to lift before the next one.
    public mutating func move(_ fingers: [(x: Double, y: Double)]) -> Direction? {
        if fingers.isEmpty { isDone = false }
        guard fingers.count >= 3 else {
            start = nil
            return nil
        }
        let x = fingers.reduce(0) { $0 + $1.x } / Double(fingers.count), y = fingers.reduce(0) { $0 + $1.y } / Double(fingers.count)
        // A finger that lands or lifts moves the middle without anything having moved.
        guard let start, start.count == fingers.count else {
            start = (x, y, fingers.count)
            return nil
        }
        let dx = x - start.x, dy = y - start.y
        guard !isDone, abs(dx) > Self.distance, abs(dx) > abs(dy) else { return nil }
        isDone = true
        return dx < 0 ? .left : .right
    }
}
