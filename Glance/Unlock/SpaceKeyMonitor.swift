// The two-path approach (HID stream, then key-press age) comes from the Glance
// reference implementation (https://github.com/jonnyoo/glance, MIT, (c) 2026
// Jonathan Zhou), including its finding that recent macOS versions stop
// delivering keyboard HID values while the lock screen is up.

import CoreGraphics
import Foundation
import GlanceCore
import IOKit.hid

/// Notices Space at the lock screen.
///
/// Not a keylogger: it runs only while the lock screen is lit and the Space
/// trigger is on. The HID callback compares against one key and discards the
/// rest. Where macOS withholds HID values, all that remains is *how long ago* a
/// key was pressed, so a press after a quiet second stands in for Space.
///
/// That fallback has no notification to wait for, so this is the app's one
/// timer: ten short reads a second, only while the lock screen is lit, and
/// it ends as soon as the HID path proves it works.
final class SpaceKeyMonitor {
    private static let quietBefore: TimeInterval = 1
    private let onPress: () -> Void
    private var manager: IOHIDManager?
    private var timer: Timer?
    private var lastPressAt: TimeInterval = 0
    private var startedAt: TimeInterval = 0

    init(onPress: @escaping () -> Void) { self.onPress = onPress }

    var isRunning: Bool { timer != nil || manager != nil }

    func start() {
        guard !isRunning else { return }
        openHID()
        startedAt = MonotonicClock.now()
        lastPressAt = startedAt - LockScreen.secondsSinceLastKeyDown
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForPress() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        guard let manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, 0)
        self.manager = nil
    }

    private func checkForPress() {
        let pressedAt = MonotonicClock.now() - LockScreen.secondsSinceLastKeyDown
        defer { lastPressAt = max(lastPressAt, pressedAt) }
        // Only a press after a quiet spell, so typing a password doesn't start a scan per key.
        if pressedAt - lastPressAt >= Self.quietBefore { onPress() }
    }

    private func openHID() {
        // Never prompts. Accessibility, which Glance already needs, covers this check.
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return }
        let manager = IOHIDManagerCreate(nil, 0)
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ] as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            let element = IOHIDValueGetElement(value)
            guard let context, IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad) else { return }
            let usage = IOHIDElementGetUsage(element)
            // Codes outside this range aren't keys.
            guard (4...0xE7).contains(usage), IOHIDValueGetIntegerValue(value) == 1 else { return }
            let isSpace = usage == UInt32(kHIDUsage_KeyboardSpacebar)
            let monitor = Unmanaged<SpaceKeyMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.keyWentDown(isSpace: isSpace) }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return
        }
        self.manager = manager
    }

    private func keyWentDown(isSpace: Bool) {
        // The keys that locked the Mac may still trickle in. Only a later press
        // proves that macOS delivers key presses at the lock screen.
        if MonotonicClock.now() - startedAt > Self.quietBefore {
            timer?.invalidate()
            timer = nil
        }
        if isSpace { onPress() }
    }
}
