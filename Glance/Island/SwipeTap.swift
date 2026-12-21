import AppKit
import GlanceCore
import os

/// Sideways swipes with three fingers, while the island is open.
///
/// macOS uses these to switch between desktops and full-screen apps, and gives apps no
/// way to claim them for a moment. So while a page is open, which means the pointer is
/// on it, an event tap takes them out of the stream. It needs the Accessibility
/// permission that the volume keys need too. Swipes up and down still open Mission
/// Control. Closed, there is no tap at all.
///
/// The events and their fields aren't documented. If Apple changes them, a swipe with
/// three fingers switches desktops again; the dots below each page still turn it.
final class SwipeTap {
    var onSwipe: ((FingerSwipe.Direction) -> Void)?
    /// A third finger is down, so what looked like scrolling isn't.
    var onFingers: (() -> Void)?
    private var tap: EventTap?

    func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let gesture = OSAllocatedUnfairLock(initialState: SwipeGesture())
        tap = EventTap(name: "swipes", types: [SwipeGesture.gesture, SwipeGesture.dockControl], receive: { [weak self] type, event in
            let (verdict, news) = gesture.withLockUnchecked { $0.receive(type: Int(type.rawValue), event) }
            if let news {
                Task { @MainActor in
                    switch news {
                    case .fingers: self?.onFingers?()
                    case .swipe(let direction): self?.onSwipe?(direction)
                    }
                }
            }
            return verdict
        }, onStall: { [weak self] in
            // Rather no swipes than slow ones. Opening the island again starts afresh.
            Task { @MainActor in self?.stop() }
        })
    }

    func stop() {
        tap?.stop()
        tap = nil
    }
}

/// Reads the swipe out of the events, and decides which of them macOS still gets.
nonisolated struct SwipeGesture: Sendable {
    enum News: Equatable { case fingers, swipe(FingerSwipe.Direction) }

    static let gesture = 29, dockControl = 30
    /// Numbers of undocumented event fields and what they contain.
    private enum Field {
        static let kind = CGEventField(rawValue: 110), motion = CGEventField(rawValue: 123), progress = CGEventField(rawValue: 124)
        static let velocityX = CGEventField(rawValue: 129), velocityY = CGEventField(rawValue: 130), phase = CGEventField(rawValue: 132)
        static let dockSwipe: Int64 = 23, horizontal: Int64 = 1, ended: Int64 = 4, cancelled: Int64 = 8
    }

    private var fingers = FingerSwipe()
    private var hasThree = false
    /// A sideways swipe is under way and macOS doesn't get to see it.
    private var isClaimed = false
    private var canReadFingers = false
    /// From macOS 27 on, the Dock waits for the end of a swipe even if it never saw the start.
    var passesEnd = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

    mutating func receive(type: Int, _ event: CGEvent) -> (EventTap.Verdict, News?) {
        if type == Self.gesture {
            let news = Self.touches(in: event).flatMap { follow($0) }
            return (isClaimed ? .keep : .pass, news)
        }
        guard type == Self.dockControl, let kind = Field.kind, event.getIntegerValueField(kind) == Field.dockSwipe,
              let motion = Field.motion, event.getIntegerValueField(motion) == Field.horizontal, let phase = Field.phase else { return (.pass, nil) }
        switch event.getIntegerValueField(phase) {
        case Field.ended, Field.cancelled:
            defer { isClaimed = false }
            var news: News?
            if isClaimed, !canReadFingers, let progress = Field.progress.map({ event.getDoubleValueField($0) }), abs(progress) > 0.15 {
                // Only a guess: positive should be the desktop on the right.
                news = .swipe(progress > 0 ? .left : .right)
            }
            guard isClaimed else { return (.pass, nil) }
            guard passesEnd else { return (.keep, news) }
            for field in [Field.progress, Field.velocityX, Field.velocityY] { if let field { event.setDoubleValueField(field, value: 0) } }
            return (.pass, news)
        default:
            isClaimed = true
            return (.keep, nil)
        }
    }

    mutating func follow(_ touches: [(x: Double, y: Double)]) -> News? {
        defer { hasThree = touches.count >= 3 }
        if touches.count >= 3 { canReadFingers = true }
        if let direction = fingers.move(touches) { return .swipe(direction) }
        return touches.count >= 3 && !hasThree ? .fingers : nil
    }

    /// Where the fingers are, or `nil` if the event says nothing about them.
    private static func touches(in event: CGEvent) -> [(x: Double, y: Double)]? {
        guard let gesture = NSEvent(cgEvent: event), gesture.type == .gesture else { return nil }
        let all = gesture.allTouches()
        guard !all.isEmpty else { return nil }
        return all.filter { !$0.isResting && !$0.phase.isDisjoint(with: [.began, .moved, .stationary]) }.map { ($0.normalizedPosition.x, $0.normalizedPosition.y) }
    }
}
