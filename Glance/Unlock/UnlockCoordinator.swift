import AppKit
import GlanceCore
import os

/// What the notch shows.
enum NotchPhase: Equatable {
    case hidden
    /// The small resting pill on the lock screen; hovering it starts a scan.
    case resting
    case looking
    case comparing
    /// Recognized; waiting for a blink or a small turn.
    case awaitingLiveness
    /// Password typed, waiting for macOS to unlock.
    case unlocking
    case success
    case failure(String)
}

/// Why face unlock isn't available right now, most important first.
enum Readiness: Equatable {
    case ready
    case notSetUp, turnedOff, permissionMissing, noPassword, noFaces, passwordNeedsReentry, sessionLocked, dataUnreadable
    case paused(PauseState), coolingDown

    var message: String {
        switch self {
        case .ready: "Face unlock is on"
        case .notSetUp: "Finish setting up Glance"
        case .turnedOff: "Face unlock is off"
        case .permissionMissing: "A permission is missing"
        case .noPassword: "No password stored"
        case .noFaces: "No face enrolled"
        case .passwordNeedsReentry: "Your password needs to be entered again"
        case .sessionLocked: "Locked. Authorize to resume"
        case .dataUnreadable: "Stored data can't be read"
        case .paused(.pausedUntilNextUnlock): "Paused until next unlock"
        case .paused(.pausedUntil(let date)): "Paused until \(date.formatted(date: .omitted, time: .shortened))"
        case .paused: "Paused"
        case .coolingDown: "Cooling down after failed scans"
        }
    }
}

/// Where an unlock's time went, for the log. Durations only.
private struct ScanTiming {
    private let began = MonotonicClock.now()
    var firstFrame, recognized, typed, unlocked: TimeInterval?

    mutating func mark(_ step: WritableKeyPath<ScanTiming, TimeInterval?>) { self[keyPath: step] = MonotonicClock.now() }

    var summary: String {
        var last = began
        let steps = [("camera", firstFrame), ("recognition", recognized), ("typing", typed), ("macOS", unlocked)].compactMap { name, time in
            time.map { time in
                defer { last = time }
                return "\(name) \(Int((time - last) * 1000))"
            }
        }
        return steps.joined(separator: ", ") + " ms, \(Int((last - began) * 1000)) ms in all"
    }
}

/// Decides when to scan and whether to type.
///
/// Rules this class exists to enforce:
///  - At most one typing attempt from the moment the Mac locks until it unlocks.
///  - Every gate in `UnlockGatekeeper` is checked with fresh evidence right
///    before typing. There is no other route to `PasswordTyper`.
///  - If that attempt doesn't unlock the Mac, the stored password is treated as
///    stale and isn't used again until the user re-enters it. Because Touch ID may
///    open the Mac right after a wrong password, macOS is asked which it was.
///  - Every failure means "do nothing". Touch ID and the password field never
///    depend on anything here.
@Observable
final class UnlockCoordinator {
    private(set) var isLocked = false
    private(set) var isTesting = false
    @ObservationIgnored var onPhase: ((NotchPhase) -> Void)?
    @ObservationIgnored var onRoomDark: (() -> Void)?
    /// Fires when a scan's lighting is no longer needed.
    @ObservationIgnored var onScanEnded: (() -> Void)?
    @ObservationIgnored var onLockChange: ((_ isLocked: Bool) -> Void)?
    @ObservationIgnored var onPasswordRejected: (() -> Void)?

    private enum Stage {
        case idle
        case waitingForPlace(since: TimeInterval)
        case scanning(typing: ManualTypingDetector)
        case typing(identity: UUID)
        /// Return was pressed; macOS is deciding.
        case confirming(identity: UUID, since: TimeInterval)
    }

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let session: SessionManager
    @ObservationIgnored private let identities: IdentityStore
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let places: PlacesMonitor
    @ObservationIgnored private let permissions: Permissions
    @ObservationIgnored let scanner: FaceScanner
    @ObservationIgnored private let system: UnlockSystem

    @ObservationIgnored private var stage = Stage.idle
    /// Exists exactly while the window server says the screen is locked.
    @ObservationIgnored private var appearance: LockAppearance?
    private var cooldown: FailureCooldown
    @ObservationIgnored private var isDisplayAwake = true
    /// False while another user's session is in front.
    @ObservationIgnored private var isSessionInFront = true
    @ObservationIgnored private var scanOnNextLock = false
    /// What to do once the display has settled. Several events may ask in a row.
    @ObservationIgnored private var requested: (scan: Bool, isManual: Bool) = (false, false)
    /// This scan recognized someone and was waiting for proof of life.
    @ObservationIgnored private var sawMatchWithoutLife = false
    @ObservationIgnored private var timing = ScanTiming()
    /// Return was pressed after our password, and whether it was right is still open.
    @ObservationIgnored private var unjudged: UUID?
    /// Set while macOS is being asked whether the typed password was right.
    @ObservationIgnored private var judgement: UUID?
    @ObservationIgnored private var events: SystemEvents?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lockCheck: Task<Void, Never>?
    /// Separate from `pending`, so a wake event can't cancel the verdict on a typed password.
    @ObservationIgnored private var confirmation: Task<Void, Never>?
    @ObservationIgnored private lazy var spaceKey = SpaceKeyMonitor { [weak self] in self?.request(.space) }

    /// Lets the lock screen appear before a scan that starts because the Mac locked.
    private static let settleDelay: Duration = .milliseconds(300)
    /// Keys tapped to wake the Mac aren't a password being typed.
    private static let typingGrace: TimeInterval = 0.3
    /// loginwindow normally answers well within a second.
    private static let confirmationLimit: TimeInterval = 4
    private static let displayChecks = 40
    /// An unlock this soon after Return was almost certainly ours.
    private static let quickUnlock: TimeInterval = 1.5
    private static let placeWait: TimeInterval = 10

    init(settings: SettingsStore, session: SessionManager, identities: IdentityStore, history: HistoryStore,
         places: PlacesMonitor, permissions: Permissions, scanner: FaceScanner, system: UnlockSystem = .live) {
        self.settings = settings
        self.session = session
        self.identities = identities
        self.history = history
        self.places = places
        self.permissions = permissions
        self.scanner = scanner
        self.system = system
        cooldown = FailureCooldown(maxFailures: settings.values.maxFailures, duration: TimeInterval(settings.values.cooldownMinutes) * 60)
    }

    func start() {
        events = SystemEvents { [weak self] in self?.handle($0) }
        syncLockState()
    }

    // MARK: Status

    var readiness: Readiness {
        let p = settings.values
        if !p.onboardingComplete { return .notSetUp }
        if !p.enabled { return .turnedOff }
        if session.isUnreadable || (session.isAuthorized && identities.problem != nil) { return .dataUnreadable }
        if !permissions.isReady { return .permissionMissing }
        if !session.vault.hasPassword { return .noPassword }
        if !identities.exist || (session.isAuthorized && identities.prepared.isEmpty) { return .noFaces }
        if p.passwordNeedsReentry { return .passwordNeedsReentry }
        if p.pause.isPaused(at: Date()) { return .paused(p.pause) }
        if !session.isAuthorized { return .sessionLocked }
        if isCoolingDown { return .coolingDown }
        return .ready
    }

    private var isCoolingDown: Bool {
        // Read without writing, so asking for the status never triggers an update.
        cooldown.until.map { MonotonicClock.now() < $0 } ?? false
    }

    func settingsChanged() {
        cooldown.maxFailures = settings.values.maxFailures
        cooldown.duration = TimeInterval(settings.values.cooldownMinutes) * 60
        session.idleLimit = settings.values.idleLimit
        updateSpaceMonitor()
    }

    // MARK: System events

    func handle(_ event: SystemEvent) {
        switch event {
        case .locked:
            syncLockState()
        case .unlocked:
            syncLockState()
        case .willSleep:
            abandonScan()
            scanner.camera.interrupt()
            places.forgetReadings()
            scanner.camera.inputMayBeStale()
            isDisplayAwake = false
            updateSpaceMonitor()
        case .displaySlept:
            // Nobody is looking at a dark screen.
            isDisplayAwake = false
            abandonScan()
            scanner.camera.interrupt()
            updateSpaceMonitor()
        case .woke:
            isDisplayAwake = true
            syncLockState()
            places.refresh()
            request(.wake)
        case .sessionLeft:
            // Another user's session is in front. Nothing may scan or type.
            abandonScan()
            scanner.camera.interrupt()
            isSessionInFront = false
            updateSpaceMonitor()
        case .sessionReturned:
            isSessionInFront = true
            isDisplayAwake = true
            syncLockState()
            request(.wake)
        }
    }

    /// Follows the window server, not the notification that prompted the check.
    /// A forged "locked" message therefore can't hand out a second attempt, and a
    /// forged "unlocked" one can't end a lock appearance early.
    private func syncLockState(retries: Int = 8) {
        lockCheck?.cancel()
        // Only a readable answer about a session that is in front counts. Anything
        // else leaves the current appearance, and its one attempt, as they are.
        if let state = system.lockState(), state.isOnConsole, state.isLocked != (appearance != nil) {
            if state.isLocked { didLock() } else { didUnlock() }
            return
        }
        // The session record can trail the notification slightly, so look again a few times.
        guard retries > 0 else { return }
        lockCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { self?.syncLockState(retries: retries - 1) }
        }
    }

    private func didLock() {
        stopTest()
        // A preview or a face capture left open must not keep the camera on.
        scanner.camera.interrupt()
        appearance = LockAppearance()
        isLocked = true
        onLockChange?(true)
        updateSpaceMonitor()
        rest()
        if scanOnNextLock {
            scanOnNextLock = false
            start(scan: true, isManual: true, after: Self.settleDelay)
        } else {
            request(.lock)
        }
    }

    private func didUnlock() {
        appearance = nil
        isLocked = false
        cancelPending()
        confirmation?.cancel()
        updateSpaceMonitor()
        let finished = stage
        stage = .idle
        scanner.cancel()
        onScanEnded?()

        cooldown.reset()
        switch finished {
        case .confirming(let identity, let since):
            let ownerTyped = userTyped(since: since)
            logTiming()
            onPhase?(ownerTyped ? .hidden : .success)
            judgePassword(typedFor: identity, probablyWorked: !ownerTyped && MonotonicClock.now() - since < Self.quickUnlock)
        case .typing:
            // Return may have just gone out. `finishedTyping` knows whether it did.
            stage = finished
        default:
            settings.values.pause = settings.values.pause.afterManualUnlock()
            onPhase?(.hidden)
            // Typed earlier, but macOS didn't unlock in time.
            if let unjudged { judgePassword(typedFor: unjudged, probablyWorked: false) }
        }
        onLockChange?(false)
        if judgement == nil, settings.values.passwordNeedsReentry { onPasswordRejected?() }
    }

    /// The Mac is open, but by our password or by a Touch ID right after it? Key
    /// presses and timing can't tell a wrong password from a right one, so ask
    /// macOS, once. Until the answer is in, the password isn't used.
    private func judgePassword(typedFor identity: UUID, probablyWorked: Bool) {
        let id = UUID(), vault = session.vault, verify = system.verify
        judgement = id
        unjudged = nil
        Task { [weak self] in
            let result = await Task.detached { () -> PasswordVerifier.Result in
                guard let password = try? vault.password() else { return .unavailable("") }
                defer { password.wipe() }
                return verify(password)
            }.value
            // A password entered in the meantime was checked on its own.
            guard let self, judgement == id else { return }
            judgement = nil
            let worked = switch result {
            case .correct: true
            case .incorrect: false
            case .unavailable: probablyWorked
            }
            guard worked else {
                passwordWasRejected()
                onPasswordRejected?()
                return
            }
            if settings.values.passwordNeedsReentry {
                // macOS was just slow. The password is fine after all.
                settings.values.passwordNeedsReentry = false
            } else { unlockSucceeded(identity) }
        }
    }

    /// The user entered a new password, so the old one's fate no longer matters.
    func passwordReplaced() {
        unjudged = nil
        judgement = nil
    }

    private func unlockSucceeded(_ identity: UUID) {
        history.record(.unlocked)
        session.recordActivity()
        identities.recordUnlock(by: identity)
    }

    /// Someone could be looking at *this* session's lock screen. Events set the
    /// flags, but the system has the last word, because wake events can be forged.
    private var canBeSeen: Bool {
        isDisplayAwake && isSessionInFront && system.lockState()?.isOnConsole == true && !system.isDisplayAsleep()
    }

    private func updateSpaceMonitor() {
        let canScan = readiness == .ready || readiness == .coolingDown
        if isLocked, canBeSeen, settings.values.triggers.contains(.space), canScan, appearance?.attemptUsed == false {
            spaceKey.start()
        } else {
            spaceKey.stop()
        }
    }

    // MARK: Starting a scan

    private func request(_ trigger: ScanTrigger) {
        guard isLocked else { return }
        // After waking or Space someone is waiting, and the camera alone takes a
        // second to power up. So don't lose any time first.
        start(scan: settings.values.triggers.contains(trigger), isManual: trigger == .space, after: trigger == .lock ? Self.settleDelay : .zero)
    }

    /// Hovering the notch.
    func retry() {
        if isLocked { beginScan(isManual: true) }
    }

    /// For "Lock and try it now": scans at the next lock even if that trigger is off.
    func lockAndScan() {
        scanOnNextLock = true
        LockScreen.lockNow()
    }

    private func start(scan: Bool, isManual: Bool, after delay: Duration) {
        requested = (requested.scan || scan, requested.isManual || isManual)
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            // After a real wake the display can take a moment to report that it's
            // on. After a forged one it never does, so stop asking soon.
            for _ in 0..<Self.displayChecks {
                guard let self, !Task.isCancelled, isDisplayAwake, isSessionInFront, system.isDisplayAsleep() else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled else { return }
            let (scan, isManual) = requested
            requested = (false, false)
            updateSpaceMonitor()
            if scan { beginScan(isManual: isManual) }
        }
    }

    private func cancelPending() {
        pending?.cancel()
        requested = (false, false)
    }

    private func beginScan(isManual: Bool) {
        switch stage {
        case .idle, .waitingForPlace: break
        default: return
        }
        guard let appearance, !appearance.attemptUsed, judgement == nil, canBeSeen else { return }
        permissions.refresh()
        session.validate()
        let readiness = readiness
        guard readiness == .ready else {
            stage = .idle
            // Say why only when asked; an automatic trigger stays silent.
            if isManual { fail(readiness.message) }
            return
        }
        // Don't turn the camera on somewhere the result could never be used.
        switch places.currentVerdict() {
        case .notRequired, .trusted: break
        case .unknown:
            // Wi-Fi needs a moment after waking. Try again when the network or location arrives.
            if case .idle = stage { stage = .waitingForPlace(since: MonotonicClock.now()) }
            places.refresh()
            return
        case .untrusted, .noPermission:
            stage = .idle
            if isManual { fail("Not at a trusted place") }
            return
        }

        sawMatchWithoutLife = false
        timing = ScanTiming()
        stage = .scanning(typing: ManualTypingDetector(startedAt: MonotonicClock.now() + Self.typingGrace))
        onPhase?(.looking)
        runScan { [weak self] in self?.finishScan($0) }
    }

    func placesChanged() {
        guard case .waitingForPlace(let since) = stage else { return }
        if MonotonicClock.now() - since > Self.placeWait { stage = .idle } else { beginScan(isManual: false) }
    }

    private func runScan(then finish: @escaping (ScanVerdict) -> Void) {
        let p = settings.values
        scanner.scan(
            identities: identities.prepared, configuration: ScanConfiguration(threshold: p.threshold, strictness: p.strictness),
            timeout: p.scanTimeout, camera: CameraPreference(primaryID: p.cameraID, externalID: p.externalCameraID)
        ) { [weak self] event in
            guard let self else { return }
            switch event {
            case .cameraReady: timing.mark(\.firstFrame)
            case .roomIsDark: if p.edgeLight { onRoomDark?() }
            case .progress(let progress):
                if progress == .awaitingLiveness { sawMatchWithoutLife = true }
                // Someone typing their password doesn't need the camera on.
                if case .scanning(let typing) = stage,
                   typing.isTyping(secondsSinceLastKeyDown: system.secondsSinceLastKeyDown(), now: MonotonicClock.now()) {
                    return abandonScan()
                }
                switch progress {
                case .looking: onPhase?(.looking)
                case .comparing: onPhase?(.comparing)
                case .awaitingLiveness: onPhase?(.awaitingLiveness)
                }
            case .finished(let verdict):
                onScanEnded?()
                finish(verdict)
            case .cameraFailed(let error):
                onScanEnded?()
                countCutShortScan()
                stage = .idle
                isTesting = false
                history.record(.cameraUnavailable)
                fail(error == .notAllowed ? "Camera access is off" : "Camera unavailable")
            }
        }
    }

    // MARK: Finishing a scan

    private func finishScan(_ verdict: ScanVerdict) {
        guard case .scanning(let typing) = stage else { return }
        stage = .idle
        switch verdict {
        case .searching: rest()
        case .rejected(let reason): recordRejection(reason)
        case .accepted(let acceptance): attemptUnlock(acceptance, typing: typing)
        }
    }

    private func recordRejection(_ reason: ScanRejection) {
        switch reason {
        case .noFace: history.record(.noFace)
        case .notRecognized: history.record(.notRecognized)
        case .spoofSuspected: history.record(.spoofSuspected)
        case .livenessUnconfirmed: history.record(.livenessUnconfirmed)
        }
        if reason.countsAsFailure, countFailure() { return fail("Too many tries. Use Touch ID or your password") }
        fail(reason.message)
    }

    /// True when this failure started the cooldown.
    private func countFailure() -> Bool {
        guard cooldown.recordFailure(at: MonotonicClock.now()) else { return false }
        history.record(.cooldownStarted)
        updateSpaceMonitor()
        return true
    }

    /// Ending a scan early must not buy a photo unlimited tries. The owner doesn't
    /// notice: any unlock resets the count.
    private func countCutShortScan() {
        guard case .scanning = stage, sawMatchWithoutLife else { return }
        history.record(.livenessUnconfirmed)
        _ = countFailure()
    }

    /// The only path to typing. All evidence is read here, at the last moment.
    private func attemptUnlock(_ acceptance: ScanAcceptance, typing: ManualTypingDetector) {
        guard var current = appearance else { return rest() }
        timing.mark(\.recognized)
        // Started before the checks, so an unlock during them is also noticed.
        let watch = LockWatch()
        permissions.refresh()
        // No answer counts as "not locked", which forbids typing.
        let lock = system.lockState() ?? LockScreen.State(isLocked: false, isOnConsole: false)
        let now = MonotonicClock.now(), p = settings.values
        let evidence = UnlockEvidence(
            now: now, sessionAuthorized: session.validate(), screenIsLocked: lock.isLocked, sessionOnConsole: lock.isOnConsole,
            acceptance: acceptance, strictness: p.strictness, accessibilityGranted: system.isAccessibilityGranted(),
            place: places.currentVerdict(), isPaused: p.pause.isPaused(at: Date()) || !p.enabled,
            isCoolingDown: isCoolingDown, passwordTrusted: session.vault.hasPassword && !p.passwordNeedsReentry && judgement == nil,
            userIsTyping: typing.isTyping(secondsSinceLastKeyDown: system.secondsSinceLastKeyDown(), now: now)
        )
        let permit: UnlockPermit
        do { permit = try UnlockGatekeeper.issuePermit(evidence, appearance: &current) } catch {
            Log.unlock.notice("blocked by \(error.gate.rawValue, privacy: .public)")
            history.record(.blocked)
            // Someone already typing doesn't need a red notch.
            return error.gate == .noManualTyping ? rest() : fail(error.gate.blockedMessage)
        }
        // Saved before typing starts: from here on this lock screen has had its one attempt.
        appearance = current
        let identity = permit.identityID
        stage = .typing(identity: identity)
        updateSpaceMonitor()
        onPhase?(.unlocking)

        let work = Self.type(from: session.vault, permit: permit, watch: watch, with: system.type)
        Task { [weak self] in
            let result = await work.value
            self?.finishedTyping(result)
        }
    }

    /// Decrypts and types off the main actor. The plaintext exists only in here.
    private static func type(
        from vault: Vault, permit: consuming UnlockPermit, watch: LockWatch,
        with type: @escaping @Sendable (SecretBuffer, consuming UnlockPermit, LockWatch) throws(TypingError) -> Void
    ) -> Task<Result<Void, TypingError>, Never> {
        // A task can't consume a captured non-copyable value directly, so it goes
        // through a box that can be emptied only once.
        let box = PermitBox(permit)
        return Task.detached(priority: .userInitiated) {
            guard let permit = box.take() else { return .failure(.permitExpired) }
            let password: SecretBuffer
            do { password = try vault.password() } catch VaultError.locked { return .failure(.sessionLocked) } catch { return .failure(.unusablePassword) }
            do throws(TypingError) {
                try type(password, permit, watch)
                return .success(())
            } catch { return .failure(error) }
        }
    }

    private func finishedTyping(_ result: Result<Void, TypingError>) {
        guard case .typing(let identity) = stage else { return }
        stage = .idle
        if case .failure(let error) = result {
            // Usually Touch ID got there first. Nothing more is typed either way.
            Log.unlock.notice("typing stopped: \(String(describing: error), privacy: .public)")
            if case .unusablePassword = error {
                passwordWasRejected()
                return fail("Use Touch ID or your password")
            }
            history.record(.typingStopped)
            return rest()
        }
        timing.mark(\.typed)
        guard isLocked else {
            logTiming()
            onPhase?(.success)
            return judgePassword(typedFor: identity, probablyWorked: true)
        }
        unjudged = identity
        stage = .confirming(identity: identity, since: MonotonicClock.now())
        confirmation = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.confirmationLimit))
            guard let self, !Task.isCancelled, case .confirming = stage else { return }
            // The window server may know about an unlock we weren't told about.
            if let state = system.lockState(), state.isOnConsole, !state.isLocked { return syncLockState() }
            stage = .idle
            passwordWasRejected()
            fail("Use Touch ID or your password")
        }
    }

    private func logTiming() {
        timing.mark(\.unlocked)
        Log.unlock.notice("timing: \(self.timing.summary, privacy: .public)")
    }

    /// The password was typed and the Mac stayed locked. It was probably changed.
    /// Using it again could trigger macOS's own login delays, so stop for good.
    private func passwordWasRejected() {
        guard !settings.values.passwordNeedsReentry else { return }
        history.record(.passwordRejected)
        settings.values.passwordNeedsReentry = true
        updateSpaceMonitor()
    }

    private func userTyped(since: TimeInterval) -> Bool {
        ManualTypingDetector(startedAt: since).isTyping(secondsSinceLastKeyDown: system.secondsSinceLastKeyDown(), now: MonotonicClock.now())
    }

    private func abandonScan() {
        cancelPending()
        switch stage {
        case .idle, .waitingForPlace, .scanning:
            countCutShortScan()
            stage = .idle
            scanner.cancel()
            onScanEnded?()
            stopTest()
            rest()
        // Typing notices a changed lock screen by itself, and confirmation must still be judged.
        case .typing, .confirming: break
        }
    }

    private func rest() { onPhase?(isLocked ? .resting : .hidden) }
    private func fail(_ message: String) { onPhase?(.failure(message)) }

    // MARK: Test scan

    /// The real recognition and liveness, with the typing left out entirely.
    func testScan() {
        guard !isLocked, !isTesting, case .idle = stage else { return }
        guard session.validate() else { return fail("Authorize Glance first") }
        guard !identities.prepared.isEmpty else { return fail("No face enrolled") }
        isTesting = true
        onPhase?(.looking)
        runScan { [weak self] verdict in
            guard let self else { return }
            isTesting = false
            switch verdict {
            case .accepted: onPhase?(.success)
            case .rejected(let reason): fail(reason.message)
            case .searching: onPhase?(.hidden)
            }
        }
    }

    func stopTest() {
        guard isTesting else { return }
        isTesting = false
        scanner.cancel()
        onScanEnded?()
        onPhase?(.hidden)
    }
}

extension ScanRejection {
    var message: String {
        switch self {
        case .noFace: "No face seen"
        case .notRecognized: "Not recognized"
        case .spoofSuspected: "That looks like a photo or screen"
        case .livenessUnconfirmed: "Try again and blink"
        }
    }
}

/// Hands a one-use permit to another task, once.
nonisolated private final class PermitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var permit: UnlockPermit?

    init(_ permit: consuming UnlockPermit) { self.permit = consume permit }

    func take() -> UnlockPermit? {
        lock.lock()
        defer { lock.unlock() }
        return permit.take()
    }
}
