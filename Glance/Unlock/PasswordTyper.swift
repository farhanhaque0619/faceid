// Posting straight to loginwindow's process, clearing the field with layout-
// independent keys, and checking the lock before every key-down follow the
// Glance reference implementation (https://github.com/jonnyoo/glance, MIT,
// (c) 2026 Jonathan Zhou).

import AppKit
import CoreGraphics
import GlanceCore

nonisolated enum TypingError: Error {
    case permitExpired, noAccessibility, noLoginWindow, sessionLocked, eventFailed
    /// Damaged, or contains something that can't be typed. Only entering it again helps.
    case unusablePassword
    /// The lock screen went away while typing.
    case lockScreenGone
}

/// The only code in the app that produces keystrokes.
///
/// Events are posted directly to this session's loginwindow process rather than
/// into the global event stream. A global key event goes to whatever has focus
/// when it is *delivered*, so a Touch ID unlock mid-typing could spill the
/// password into an open document. A key sent to loginwindow can't reach any
/// other app, no matter what happens in between.
nonisolated enum PasswordTyper {
    private static let loginWindowPath = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"
    /// Far more than typing takes. A process that was suspended midway must not
    /// carry on later, on the strength of an old face match.
    private static let timeLimit: TimeInterval = 2

    /// Any app may claim loginwindow's bundle identifier, so the running file must
    /// be the one on the sealed system volume. Lists only this GUI session's
    /// processes, so never another user's loginwindow.
    private static func loginWindow() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").map(\.processIdentifier).first { pid in
            var path = [UInt8](repeating: 0, count: 4096)
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            return length > 0 && String(decoding: path.prefix(Int(length)), as: UTF8.self) == loginWindowPath
        }
    }

    /// Consumes the permit, so each gate check buys exactly one call. Blocking.
    static func type(_ password: SecretBuffer, permit: consuming UnlockPermit, watch: LockWatch) throws(TypingError) {
        defer { password.wipe() }
        guard permit.isValid(at: MonotonicClock.now()) else { throw .permitExpired }
        guard AXIsProcessTrusted() else { throw .noAccessibility }
        guard let pid = loginWindow() else { throw .noLoginWindow }
        guard let keystrokes = SecretKeystrokes(password) else { throw .unusablePassword }
        defer { keystrokes.wipe() }

        let keyboard = Keyboard(source: CGEventSource(stateID: .hidSystemState), pid: pid, watch: watch, deadline: MonotonicClock.now() + timeLimit)
        // Remove stray characters (like the Space that started the scan). Arrow and
        // Delete sit in the same place on every layout; Command-A does not.
        try keyboard.press(0x7C, command: true)
        try keyboard.press(0x33, command: true)
        for batch in keystrokes.batches { try keyboard.type(batch, from: keystrokes) }
        try keyboard.press(0x24)
    }

    private struct Keyboard {
        let source: CGEventSource?
        let pid: pid_t
        let watch: LockWatch
        let deadline: TimeInterval

        func press(_ key: CGKeyCode, command: Bool = false) throws(TypingError) {
            let (down, up) = try pair(key)
            guard command else { return try post(down, up) }
            let (commandDown, commandUp) = try pair(0x37)
            commandDown.flags = .maskCommand
            down.flags = .maskCommand
            up.flags = .maskCommand
            try requireLocked()
            send(commandDown)
            // Released on every path, so Command is never left held down.
            defer { send(commandUp) }
            try post(down, up)
        }

        func type(_ batch: Range<Int>, from keystrokes: SecretKeystrokes) throws(TypingError) {
            let (down, up) = try pair(0)
            let filled: Void? = keystrokes.withBatch(batch) { text, count in
                down.keyboardSetUnicodeString(stringLength: count, unicodeString: text)
                up.keyboardSetUnicodeString(stringLength: count, unicodeString: text)
            }
            guard filled != nil else { throw .eventFailed }
            try post(down, up)
        }

        private func pair(_ key: CGKeyCode) throws(TypingError) -> (CGEvent, CGEvent) {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { throw .eventFailed }
            // New events inherit modifiers held on the real keyboard, which would change what is typed.
            down.flags = []
            up.flags = []
            return (down, up)
        }

        private func requireLocked() throws(TypingError) {
            guard watch.isStillLocked() else { throw .lockScreenGone }
            guard MonotonicClock.now() <= deadline else { throw .permitExpired }
        }

        /// The lock is checked before every key-down; the key-up always follows.
        private func post(_ down: CGEvent, _ up: CGEvent) throws(TypingError) {
            try requireLocked()
            send(down)
            send(up)
        }

        private func send(_ event: CGEvent) {
            event.postToPid(pid)
            usleep(8_000)
        }
    }
}
