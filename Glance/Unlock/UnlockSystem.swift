import AppKit
@preconcurrency import ApplicationServices
import GlanceCore

/// Everything the coordinator asks of macOS, in one place, so that its rules can
/// be run against a simulated Mac (Tools/UnlockCheck.swift). The app uses `live`.
nonisolated struct UnlockSystem: Sendable {
    var lockState: @Sendable () -> LockScreen.State?
    var isDisplayAsleep: @Sendable () -> Bool
    var secondsSinceLastKeyDown: @Sendable () -> TimeInterval
    var isAccessibilityGranted: @Sendable () -> Bool
    var verify: @Sendable (SecretBuffer) -> PasswordVerifier.Result
    var type: @Sendable (SecretBuffer, consuming UnlockPermit, LockWatch) throws(TypingError) -> Void

    static let live = UnlockSystem(
        lockState: { LockScreen.state() },
        isDisplayAsleep: { LockScreen.isDisplayAsleep },
        secondsSinceLastKeyDown: { LockScreen.secondsSinceLastKeyDown },
        isAccessibilityGranted: { AXIsProcessTrusted() },
        verify: { PasswordVerifier.verify($0) },
        type: { (password, permit, watch) throws(TypingError) in try PasswordTyper.type(password, permit: permit, watch: watch) }
    )
}
