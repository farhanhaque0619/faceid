import AppKit
import GlanceCore

/// The screen feature the island grows out of.
struct IslandAnchor: Equatable {
    /// The camera housing's size, or the resting pill's.
    var size: CGSize
    /// Attached to the top edge of the screen, as opposed to a floating pill.
    var hasNotch: Bool

    static let pill = IslandAnchor(size: CGSize(width: 78, height: 22), hasNotch: false)

    init(size: CGSize, hasNotch: Bool) {
        self.size = size
        self.hasNotch = hasNotch
    }

    /// How far down the camera housing reaches. macOS gives it in whole points, and in a scaled
    /// resolution the housing can reach part of a point further: on a 14-inch MacBook Pro at
    /// 1800 x 1169 it says 38 and the housing reaches about 38.5, so it showed below the island
    /// as a thin black lip. The menu bar is made tall enough to clear it, so the island ends
    /// where the menu bar ends, never more than a point below what macOS says.
    static func housingHeight(inset: CGFloat, menuBar: CGFloat) -> CGFloat {
        menuBar >= inset && menuBar <= inset + 1 ? menuBar : inset + 1
    }

    init(screen: NSScreen, preferences: IslandPreferences = IslandPreferences()) {
        let inset = screen.safeAreaInsets.top
        if inset > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            self.init(size: CGSize(width: screen.frame.width - left.width - right.width, height: Self.housingHeight(inset: inset, menuBar: screen.frame.maxY - screen.visibleFrame.maxY)), hasNotch: true)
        } else if preferences.simulatesNotch {
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            self.init(size: CGSize(width: 190, height: menuBar > 10 ? menuBar : 24), hasNotch: true)
        } else {
            self = .pill
            return
        }
        size.width += preferences.widthAdjustment
        size.height = max(16, size.height + preferences.heightAdjustment)
    }
}

/// Where things go on an opened page. The camera takes the middle of the top edge, so a
/// page starts in the two corners beside it.
struct PageMetrics: Equatable {
    let size: CGSize
    /// Free width on either side of the camera, and how far down the camera reaches.
    let corner: CGFloat, inset: CGFloat
    /// The cover in the left corner, or what mirrors it on the right.
    let square: CGFloat
    static let edge: CGFloat = 18
    /// The end of the first block: a square, or two lines of text below the camera.
    let top: CGFloat

    /// `isCompact`: the first block is all there is.
    init(anchor: IslandAnchor, isCompact: Bool = false) {
        inset = anchor.hasNotch ? anchor.size.height : 0
        let width = max(380, inset > 0 ? anchor.size.width + 160 : 0)
        corner = inset > 0 ? (width - anchor.size.width) / 2 : width / 2
        top = max(74, inset + 36)
        square = min(top - Self.edge, corner - Self.edge - 6)
        size = CGSize(width: width, height: top + (isCompact ? 46 : 104))
    }
}

/// The cover and the waveform beside the closed notch: squares with the same gap to every
/// edge, so their corners follow the island's.
struct WingMetrics: Equatable {
    let height: CGFloat, gap: CGFloat, side: CGFloat, radius: CGFloat
    /// Added to the notch on each side.
    let wing: CGFloat

    init(anchor: IslandAnchor) {
        height = anchor.hasNotch ? anchor.size.height : 32
        gap = anchor.hasNotch ? (height * 0.21).rounded() : 6
        side = height - 2 * gap
        radius = anchor.hasNotch ? max(IslandLayout.wingRadius - gap, 4) : 7
        wing = gap + side + gap
    }
}

/// Alcove (https://tryalcove.com) draws its own, wider notch over the real one while
/// the Mac is locked. Measured from a screenshot of version 1.7.11: on a notch of
/// 220 x 38 points it is 294 x 38, with 6 point curves at the top.
enum Alcove {
    /// Added to the real notch's width, half on each side.
    static let extraWidth: CGFloat = 74
    static let flare: CGFloat = 6
    /// A little rounder than Alcove's own corners, so ours never show behind them.
    static let radius: CGFloat = 16
    /// How far the Minimal style reaches past Alcove's notch on each side.
    static let wing: CGFloat = 44
}

/// Every measurement for one state. Moving between states means moving between two of these.
struct IslandLayout: Equatable {
    var size: CGSize
    var radius: CGFloat
    /// Outward curve where the island meets the top of the screen. Notch only.
    var flare: CGFloat
    /// Distance from the top of the screen.
    var top: CGFloat
    /// Face unlock's parts, relative to the island's top center.
    var glyph: CGPoint
    var glyphScale: CGFloat
    var padlock: CGPoint
    var showsContent = false
    var showsPadlock = false
    var labelY: CGFloat
    var showsLabel = false

    static let pillGap: CGFloat = 7
    /// The corners of the closed island while it shows something beside the notch.
    static let wingRadius: CGFloat = 14
    /// The line with a new song's name.
    static let peekHeight: CGFloat = 28

    /// Just a shape, with face unlock's parts folded away in its middle.
    static func plain(_ size: CGSize, radius: CGFloat, flare: CGFloat, top: CGFloat) -> IslandLayout {
        let middle = CGPoint(x: 0, y: min(size.height, 38) / 2)
        return IslandLayout(size: size, radius: radius, flare: flare, top: top, glyph: middle, glyphScale: 0.2, padlock: middle, labelY: middle.y)
    }

    /// `content` is the width that a level or notice needs, see `WingsContent`.
    static func make(
        _ scene: IslandScene, anchor: IslandAnchor, style: NotchStyle = .original, fit: NotchSize = .standard, content: CGFloat = 0, label: CGFloat = 0,
        isCompact: Bool = false
    ) -> IslandLayout {
        let closed = anchor.size, notch = anchor.hasNotch
        switch scene {
        case .scan(let phase): return scan(phase, anchor: anchor, style: style, fit: fit, labelWidth: label)
        case .hidden:
            // A pill slides out of sight; a notch simply is the notch.
            return plain(closed, radius: notch ? 11 : closed.height / 2, flare: 0, top: notch ? 0 : -closed.height - 12)
        case .idle:
            return plain(closed, radius: notch ? 11 : closed.height / 2, flare: 0, top: notch ? 0 : pillGap)
        case .level, .notice:
            return notch
                ? plain(CGSize(width: content, height: closed.height), radius: 14, flare: 6, top: 0)
                : plain(CGSize(width: content, height: 36), radius: 18, flare: 0, top: pillGap)
        case .media, .status:
            return notch
                ? plain(CGSize(width: content, height: closed.height), radius: wingRadius, flare: 6, top: 0)
                : plain(CGSize(width: content, height: 32), radius: 16, flare: 0, top: pillGap)
        case .peek:
            return notch
                ? plain(CGSize(width: content, height: closed.height + peekHeight), radius: 20, flare: 7, top: 0)
                : plain(CGSize(width: content, height: 32 + peekHeight), radius: 22, flare: 0, top: pillGap)
        case .page:
            return plain(PageMetrics(anchor: anchor, isCompact: isCompact).size, radius: 36, flare: notch ? 10 : 0, top: notch ? 0 : pillGap)
        }
    }

    private static func scan(_ phase: NotchPhase, anchor: IslandAnchor, style: NotchStyle, fit: NotchSize, labelWidth: CGFloat) -> IslandLayout {
        let closed = anchor.size, notch = anchor.hasNotch, hasLabel = labelWidth > 0
        let besideAlcove = notch && fit == .alcove, alcoveWidth = closed.width + Alcove.extraWidth
        if phase == .hidden { return make(.hidden, anchor: anchor) }
        if phase == .resting {
            // Next to Alcove, its notch is the resting shape. Otherwise the real one is.
            return besideAlcove
                ? plain(CGSize(width: alcoveWidth, height: closed.height), radius: Alcove.radius, flare: Alcove.flare, top: 0)
                : make(.idle, anchor: anchor)
        }
        switch style {
        case .original:
            let glyphY = notch ? closed.height + 42 : 46, base = notch ? closed.height + 86 : 92
            return IslandLayout(
                size: CGSize(
                    width: max(besideAlcove ? alcoveWidth : notch ? closed.width + 24 : 132, labelWidth + 44), height: base + (hasLabel ? 24 : 0)
                ),
                radius: notch ? 34 : 36, flare: besideAlcove ? Alcove.flare : notch ? 12 : 0, top: notch ? 0 : pillGap,
                glyph: CGPoint(x: 0, y: glyphY), glyphScale: 1, padlock: CGPoint(x: 0, y: glyphY),
                showsContent: true, showsPadlock: false, labelY: base + 2, showsLabel: hasLabel
            )
        case .minimal:
            let height = notch ? closed.height + 3 : 34
            // Alcove covers its own width, so next to it everything moves out to the sides.
            let width = max(besideAlcove ? alcoveWidth + 2 * Alcove.wing : notch ? closed.width + 80 : 126, labelWidth + 40), side = width / 2 - 21
            return IslandLayout(
                size: CGSize(width: width, height: height + (hasLabel ? 24 : 0)),
                radius: notch ? 16 : 17, flare: notch ? 8 : 0, top: notch ? 0 : pillGap,
                glyph: CGPoint(x: -side, y: height / 2), glyphScale: 0.36, padlock: CGPoint(x: side, y: height / 2),
                // Alcove shows a padlock already.
                showsContent: true, showsPadlock: !besideAlcove, labelY: height + 8, showsLabel: hasLabel
            )
        }
    }
}
