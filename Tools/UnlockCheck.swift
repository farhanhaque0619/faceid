// Runs the real UnlockCoordinator, vault and gates against a simulated Mac and a
// scripted camera. Nothing is typed, locked or shown. Run by scripts/unlock-check.sh.
import AppKit
import CryptoKit
@testable import GlanceCore
import LocalAuthentication
import os

/// An unprotected key in memory, for made-up passwords only.
nonisolated final class SampleKeyStore: SessionKeyStore {
    let name = "sample"
    private let key = SymmetricKey(size: .bits256)
    func hasKey() -> Bool { true }
    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey { key }
    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey { key }
    func deleteKey() throws {}
}

final class GrantedPermissions: Permissions {
    override var isReady: Bool { true }
    override func refresh() {}
}

/// Says whatever the scenario wants, instead of using a camera.
final class ScriptedScanner: FaceScanner {
    /// Empty means "recognized, and blinked".
    var events: [FaceScanner.Event] = []
    /// Between events, and before the match.
    var pace: TimeInterval = 0.08
    var scans = 0
    private var run: Task<Void, Never>?

    override func scan(
        identities: [PreparedIdentity], configuration: ScanConfiguration, timeout: TimeInterval,
        camera preference: CameraPreference, onEvent: @escaping @MainActor (FaceScanner.Event) -> Void
    ) {
        scans += 1
        let events = events, pace = pace
        run = Task {
            for event in events {
                try? await Task.sleep(for: .seconds(pace))
                if Task.isCancelled { return }
                onEvent(event)
            }
            guard events.isEmpty, let identity = identities.first else { return }
            try? await Task.sleep(for: .seconds(pace))
            if Task.isCancelled { return }
            onEvent(.finished(.accepted(ScanAcceptance(
                identityID: identity.id, name: identity.name, score: 0.9, confirmedBy: .blink, time: MonotonicClock.now()
            ))))
        }
    }

    override func cancel() { run?.cancel() }
}

/// What the window server, keyboard and login window would do.
nonisolated final class SimulatedMac: Sendable {
    struct State {
        var lock: LockScreen.State? = .init(isLocked: false, isOnConsole: true)
        var displayAsleep = false
        var lastKeyAt = -1000.0
        var password = "right"
        var typed: [String] = []
        var directoryIsReachable = true
        /// Keys stop going through partway, so nobody knows whether the password is right.
        var typingBreaks = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    var typed: [String] { state.withLock { $0.typed } }
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    func pressKey() { set { $0.lastKeyAt = MonotonicClock.now() } }

    func system(onCorrectPassword: @escaping @Sendable () -> Void) -> UnlockSystem {
        UnlockSystem(
            lockState: { self.state.withLock { $0.lock } },
            isDisplayAsleep: { self.state.withLock { $0.displayAsleep } },
            secondsSinceLastKeyDown: { MonotonicClock.now() - self.state.withLock { $0.lastKeyAt } },
            isAccessibilityGranted: { true },
            verify: { password in
                let text = password.withBytes { String(decoding: $0, as: UTF8.self) }
                return self.state.withLock { $0.directoryIsReachable ? ($0.password == text ? .correct : .incorrect) : .unavailable("") }
            },
            type: { (password, permit, _) throws(TypingError) in
                defer { password.wipe() }
                guard permit.isValid(at: MonotonicClock.now()) else { throw .permitExpired }
                let text = password.withBytes { String(decoding: $0, as: UTF8.self) }
                let (isRight, breaks) = self.state.withLock { state in
                    state.typed.append(text)
                    return (state.password == text && state.lock?.isLocked == true, state.typingBreaks)
                }
                if breaks { throw .eventFailed }
                if isRight { onCorrectPassword() }
            }
        )
    }
}

final class Scenario {
    let mac = SimulatedMac()
    let scanner = ScriptedScanner()
    let settings: SettingsStore
    let history: HistoryStore
    let session: SessionManager
    let folder: URL
    private(set) var coordinator: UnlockCoordinator!
    private(set) var phases: [NotchPhase] = []
    private(set) var prompts = 0

    /// `macOSTakes`: from Return to the Mac being open.
    init(stored: String = "right", macOSTakes delay: TimeInterval = 0.3, prepare: (Scenario) -> Void = { _ in }) async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "glance-unlock-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A path as the suite name keeps the file out of the user's Preferences folder.
        settings = SettingsStore(defaults: UserDefaults(suiteName: folder.appending(path: "preferences").path)!)
        settings.values.onboardingComplete = true
        history = HistoryStore(directory: folder)
        let vault = Vault(directory: folder, keyStore: SampleKeyStore())
        session = SessionManager(vault: vault, idleLimit: nil) { _ in LAContext() }
        let identities = IdentityStore(vault: vault)
        try await session.authorize(reason: "")
        identities.reload()
        let embedding = Embedding(raw: (0..<512).map { Float($0 % 7) + 1 })!
        try identities.save(FaceIdentity(
            name: "Me", samples: [FaceSample(embedding: embedding, pose: .center, quality: 1)], modelID: ArcFaceEmbedder.currentModelID
        ))
        try vault.storePassword(SecretBuffer(utf8: stored))
        let system = mac.system { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { self?.unlock() } }
        }
        coordinator = UnlockCoordinator(
            settings: settings, session: session, identities: identities, history: history, places: PlacesMonitor(settings: settings),
            permissions: GrantedPermissions(), scanner: scanner, system: system
        )
        coordinator.onPhase = { [weak self] in self?.phases.append($0) }
        coordinator.onPasswordRejected = { [weak self] in self?.prompts += 1 }
        prepare(self)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    func lock() {
        mac.set { $0.lock = .init(isLocked: true, isOnConsole: true) }
        coordinator.handle(.locked)
    }
    /// However it happened: our password, Touch ID, or the owner typing.
    func unlock() {
        mac.set { $0.lock = .init(isLocked: false, isOnConsole: true) }
        coordinator.handle(.unlocked)
    }
    func wake() { coordinator.handle(.woke) }
    func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .seconds(seconds)) }
    var outcomes: [UnlockOutcome] { history.history.entries.reversed().map(\.outcome) }
    var needsReentry: Bool { settings.values.passwordNeedsReentry }
}

@main
enum UnlockCheck {
    private static var failures = 0

    private static func expect(_ condition: Bool, _ what: String, _ scenario: Scenario) {
        guard !condition else { return }
        failures += 1
        print("        FAILED: \(what). typed \(scenario.mac.typed), outcomes \(scenario.outcomes.map(\.rawValue)), re-entry \(scenario.needsReentry), scans \(scenario.scanner.scans)")
    }

    private struct Case {
        let name: String
        let run: @MainActor () async throws -> Void
        init(_ name: String, _ run: @escaping @MainActor () async throws -> Void) { (self.name, self.run) = (name, run) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            // Side by side: they mostly wait.
            let runs = cases.map { item in
                Task {
                    let before = failures
                    do { try await item.run() } catch {
                        failures += 1
                        print("        FAILED: \(error)")
                    }
                    print(failures == before ? "  ok    \(item.name)" : "  FAIL  \(item.name) (or one running beside it)")
                }
            }
            for run in runs { await run.value }
            print(failures == 0 ? "All \(cases.count) unlock scenarios passed." : "\(failures) check(s) failed.")
            exit(failures == 0 ? 0 : 1)
        }
        NSApplication.shared.run()
    }

    private static let cases = [
        Case("wake unlocks once and keeps the password") {
            let s = try await Scenario()
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(1.5)
            expect(s.mac.typed == ["right"] && s.outcomes == [.unlocked] && !s.needsReentry && s.phases.contains(.success), "one clean unlock", s)
            s.lock(); s.wake()
            await s.wait(1.5)
            expect(s.mac.typed.count == 2 && !s.needsReentry, "the next lock screen gets its own attempt", s)
        },
        Case("waking starts the scan at once, and the keys that woke the Mac don't stop it") {
            let s = try await Scenario { $0.scanner.pace = 0.6 }
            defer { s.cleanUp() }
            s.lock()
            s.mac.pressKey()
            s.wake()
            await s.wait(0.05)
            expect(s.scanner.scans == 1, "no pause before the camera", s)
            s.mac.pressKey()
            await s.wait(0.15)
            s.mac.pressKey()
            await s.wait(1.2)
            expect(s.scanner.scans == 1 && s.outcomes == [.unlocked], "unlocks all the same", s)
        },
        Case("a wrong password is typed once, whatever happens next") {
            let s = try await Scenario(stored: "old")
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(0.8)
            for _ in 0..<3 { s.wake(); s.coordinator.retry(); await s.wait(0.5) }
            await s.wait(3)
            s.wake(); s.coordinator.retry()
            s.coordinator.handle(.displaySlept); s.wake()
            await s.wait(0.6)
            expect(s.mac.typed == ["old"] && s.needsReentry && s.prompts == 0, "no retry, no prompt while locked", s)
            s.unlock()
            await s.wait(0.5)
            expect(s.prompts == 1 && s.needsReentry, "asks for the new password afterwards", s)
            s.lock(); s.wake()
            await s.wait(1)
            expect(s.mac.typed == ["old"], "never typed again", s)
        },
        Case("a wrong password followed at once by Touch ID isn't called a success") {
            let s = try await Scenario(stored: "old")
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(1)
            expect(s.mac.typed == ["old"], "typed once", s)
            s.unlock()
            await s.wait(0.5)
            expect(s.needsReentry && s.prompts == 1 && !s.outcomes.contains(.unlocked), "recognized as wrong", s)
            s.lock(); s.wake()
            await s.wait(1)
            expect(s.mac.typed == ["old"], "never typed again", s)
        },
        Case("a right password isn't blamed when the owner starts typing right away") {
            let s = try await Scenario(macOSTakes: 0.6)
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(0.9)
            s.mac.pressKey()
            await s.wait(1)
            expect(s.mac.typed == ["right"] && !s.needsReentry && s.prompts == 0, "password kept", s)
        },
        Case("a right password isn't blamed when macOS is slow") {
            let s = try await Scenario(macOSTakes: 5)
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(5)
            expect(s.needsReentry, "distrusted while the Mac stays locked", s)
            await s.wait(1.5)
            expect(s.mac.typed == ["right"] && !s.needsReentry && s.prompts == 0, "cleared once macOS confirms it", s)
        },
        Case("with no answer from the directory, only a quick unlock counts as ours") {
            let quick = try await Scenario { $0.mac.set { $0.directoryIsReachable = false } }
            let slow = try await Scenario(stored: "old") { $0.mac.set { $0.directoryIsReachable = false } }
            defer { quick.cleanUp(); slow.cleanUp() }
            for s in [quick, slow] { s.lock(); s.wake() }
            await slow.wait(2.8)
            slow.unlock()
            await slow.wait(0.5)
            expect(!quick.needsReentry, "quick unlock trusted", quick)
            expect(slow.needsReentry, "late unlock not trusted", slow)
        },
        Case("a gap in the lock state or a forged unlock message buys no second attempt") {
            // The password isn't known to be wrong here, so only the used-up attempt stands in the way.
            let s = try await Scenario { $0.mac.set { $0.typingBreaks = true } }
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(0.8)
            s.mac.set { $0.lock = nil }
            s.coordinator.handle(.unlocked); s.wake()
            await s.wait(0.5)
            s.mac.set { $0.lock = .init(isLocked: false, isOnConsole: false) }
            s.coordinator.handle(.unlocked)
            s.mac.set { $0.lock = .init(isLocked: true, isOnConsole: true) }
            s.coordinator.handle(.unlocked); s.coordinator.handle(.locked); s.wake()
            await s.wait(1)
            expect(s.mac.typed == ["right"] && s.scanner.scans == 1 && !s.needsReentry, "still the same lock screen", s)
            s.unlock()
            await s.wait(0.3)
            s.lock(); s.wake()
            await s.wait(0.8)
            expect(s.mac.typed.count == 2, "a real unlock does start a new one", s)
        },
        Case("no scan for a forged wake on a dark display, or behind another user") {
            let dark = try await Scenario { $0.mac.set { $0.displayAsleep = true } }
            let behind = try await Scenario()
            defer { dark.cleanUp(); behind.cleanUp() }
            dark.lock(); dark.wake()
            behind.mac.set { $0.displayAsleep = true }
            behind.lock()
            behind.coordinator.handle(.sessionLeft)
            behind.mac.set { $0.lock = .init(isLocked: true, isOnConsole: false); $0.displayAsleep = false }
            behind.wake(); behind.coordinator.retry()
            await dark.wait(3)
            expect(dark.scanner.scans == 0 && dark.mac.typed.isEmpty, "dark display", dark)
            expect(behind.scanner.scans == 0 && behind.mac.typed.isEmpty, "another user in front", behind)
        },
        Case("a display that is slow to come on after waking still gets its one scan") {
            let s = try await Scenario { $0.mac.set { $0.displayAsleep = true } }
            defer { s.cleanUp() }
            s.lock(); s.wake()
            await s.wait(0.9)
            expect(s.scanner.scans == 0, "waits for the display", s)
            s.mac.set { $0.displayAsleep = false }
            await s.wait(1.5)
            expect(s.scanner.scans == 1 && s.outcomes == [.unlocked], "then scans", s)
        },
        Case("cutting scans short with a key press ends in the cooldown") {
            let s = try await Scenario {
                $0.scanner.events = [.progress(.comparing), .progress(.awaitingLiveness), .progress(.looking)]
                $0.scanner.pace = 0.2
            }
            defer { s.cleanUp() }
            s.lock()
            for _ in 0..<5 {
                s.coordinator.retry()
                // After the match at 0.4 s, before the progress report at 0.6 s.
                await s.wait(0.5)
                s.mac.pressKey()
                await s.wait(0.3)
                s.mac.set { $0.lastKeyAt = -1000 }
            }
            expect(s.outcomes.contains(.cooldownStarted) && s.mac.typed.isEmpty, "cooldown after five", s)
            expect(s.coordinator.readiness == .coolingDown, "reports it", s)
        },
        Case("nothing is typed over the owner, after Touch ID, when paused or when the session locks mid-scan") {
            let typing = try await Scenario(), opened = try await Scenario(), paused = try await Scenario(), expired = try await Scenario()
            defer { for s in [typing, opened, paused, expired] { s.cleanUp() } }
            paused.settings.values.pause = .pausedIndefinitely
            // The match comes after 1 s.
            for s in [typing, opened, paused, expired] { s.scanner.pace = 1; s.lock(); s.wake() }
            await typing.wait(0.6)
            typing.mac.pressKey()
            opened.unlock()
            expired.session.lock()
            await typing.wait(1)
            for (s, why) in [(typing, "owner typing"), (opened, "already open"), (paused, "paused"), (expired, "session locked")] {
                expect(s.mac.typed.isEmpty, "nothing typed: \(why)", s)
            }
            for s in [typing, opened, expired] { expect(s.scanner.scans == 1, "a scan was under way", s) }
            expect(paused.scanner.scans == 0, "no camera while paused", paused)
        },
        Case("a damaged password file turns face unlock off and says so") {
            let s = try await Scenario()
            defer { s.cleanUp() }
            try Data("damaged".utf8).write(to: s.folder.appending(path: "password.sealed"))
            s.lock(); s.wake()
            await s.wait(0.8)
            s.unlock()
            await s.wait(0.3)
            expect(s.mac.typed.isEmpty && s.needsReentry && s.prompts == 1, "asks for the password", s)
        },
        Case("a test scan never types") {
            let s = try await Scenario()
            defer { s.cleanUp() }
            s.coordinator.testScan()
            await s.wait(0.6)
            expect(s.mac.typed.isEmpty && s.scanner.scans == 1 && s.phases.last == .success, "shows the result only", s)
            s.coordinator.testScan()
            s.lock()
            await s.wait(0.6)
            expect(s.mac.typed.isEmpty, "locking during a test scan types nothing", s)
        },
    ]
}
