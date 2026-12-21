// Adapted from SkyLightWindow by Lakr233 (https://github.com/Lakr233/SkyLightWindow,
// MIT) by way of the Glance reference implementation (MIT, (c) 2026 Jonathan Zhou).

import AppKit

/// Makes a window visible above the lock screen.
///
/// No public API can do this: window levels only order windows *within* a space,
/// and the lock screen lives in a higher one. So this asks the window server, via
/// private SkyLight functions, for a space at the level Notification Center uses
/// on the lock screen, and puts the window there while the Mac is locked.
///
/// Limits: undocumented, so any macOS update may break it, and it rules out the
/// Mac App Store. It only affects drawing. If a symbol is missing, `shared` is
/// `nil`, the notch isn't visible on the lock screen, and unlocking still works.
final class LockScreenSpace {
    static let shared = LockScreenSpace()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CreateSpace = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
    private typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Int32

    /// Where Notification Center draws while the screen is locked.
    private static let level: Int32 = 400

    private let connection: Int32
    private let space: Int32
    private let addWindows: AddWindows
    private let removeWindows: RemoveWindows

    private init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let mainConnection = dlsym(library, "SLSMainConnectionID"), let createSpace = dlsym(library, "SLSSpaceCreate"),
              let setLevel = dlsym(library, "SLSSpaceSetAbsoluteLevel"), let showSpaces = dlsym(library, "SLSShowSpaces"),
              let add = dlsym(library, "SLSSpaceAddWindowsAndRemoveFromSpaces"), let remove = dlsym(library, "SLSRemoveWindowsFromSpaces")
        else { return nil }
        addWindows = unsafeBitCast(add, to: AddWindows.self)
        removeWindows = unsafeBitCast(remove, to: RemoveWindows.self)
        connection = unsafeBitCast(mainConnection, to: MainConnection.self)()
        // With any other second argument, Finder draws desktop icons into the new space.
        space = unsafeBitCast(createSpace, to: CreateSpace.self)(connection, 1, 0)
        _ = unsafeBitCast(setLevel, to: SetLevel.self)(connection, space, Self.level)
        _ = unsafeBitCast(showSpaces, to: ShowSpaces.self)(connection, [space] as CFArray)
    }

    /// Only while the screen is locked.
    func add(_ window: NSWindow) { _ = addWindows(connection, space, [window.windowNumber] as CFArray, 7) }
    func remove(_ window: NSWindow) { _ = removeWindows(connection, [window.windowNumber] as CFArray, [space] as CFArray) }
}

/// A clear panel that never takes focus, for the notch and the edge light.
///
/// With `isInteractive`, clicks on what is drawn come here and clicks on clear parts
/// go to whatever is behind. The window server does this by itself, but only as long as
/// `ignoresMouseEvents` is never set, not even to false.
final class OverlayPanel: NSPanel {
    private var isInLockScreenSpace = false

    init(size: CGSize, level: Int, content: NSView, isInteractive: Bool = false) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        if !isInteractive { ignoresMouseEvents = true }
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        self.level = NSWindow.Level(rawValue: level)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// The menu bar would otherwise push the panel down from the screen's top edge.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(onLockScreen: Bool) {
        orderFrontRegardless()
        setOnLockScreen(onLockScreen)
    }

    func setOnLockScreen(_ locked: Bool) {
        guard locked != isInLockScreenSpace, let space = LockScreenSpace.shared else { return }
        if locked { space.add(self) } else { space.remove(self) }
        isInLockScreenSpace = locked
    }

    func dismiss() {
        setOnLockScreen(false)
        orderOut(nil)
    }
}
