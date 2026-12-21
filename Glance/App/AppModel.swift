import AppKit
import GlanceCore
import ServiceManagement

/// Creates the app's parts and connects them. The parts don't know each other.
@Observable
final class AppModel {
    let settings: SettingsStore
    let history: HistoryStore
    let permissions = Permissions()
    let updates: Updater
    let session: SessionManager
    let identities: IdentityStore
    let places: PlacesMonitor
    let coordinator: UnlockCoordinator
    let island: IslandServices
    @ObservationIgnored let notch: NotchController
    @ObservationIgnored let edgeLight = EdgeLightController()

    /// Something went wrong that the user should read. Shown as an alert.
    var alert: String?
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    /// The vault's files aren't observable, so views that show them depend on this.
    private var revision = 0
    @ObservationIgnored private let directory: URL
    @ObservationIgnored var onStatusChange: (() -> Void)?
    @ObservationIgnored var onNeedsPassword: (() -> Void)?
    /// Glance was updated by hand: ask once whether it should do that itself.
    @ObservationIgnored var onAskAboutUpdates: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    static let lastVersionKey = "lastVersion"
    @ObservationIgnored private var wrongPasswords: [TimeInterval] = []
    @ObservationIgnored private var resumeTimer: Task<Void, Never>?

    var vault: Vault { session.vault }
    /// The settings as something views can bind to.
    var preferences: Preferences {
        get { settings.values }
        set { settings.values = newValue }
    }

    var readiness: Readiness {
        _ = revision
        return coordinator.readiness
    }
    var hasPassword: Bool {
        _ = revision
        return vault.hasPassword
    }

    /// The parameters exist so the screens can be rendered with sample data.
    init(
        directory: URL = AppPaths.support, defaults: UserDefaults = .standard, keyStore: (any SessionKeyStore)? = nil, updates: Updater = Updater(),
        authenticate: @escaping SessionManager.Authenticator = SessionManager.askOwner
    ) {
        self.directory = directory
        self.defaults = defaults
        self.updates = updates
        settings = SettingsStore(defaults: defaults)
        history = HistoryStore(directory: directory)
        let vault = Vault(directory: directory, keyStore: keyStore ?? KeyStores.preferred(directory: directory))
        session = SessionManager(vault: vault, idleLimit: settings.values.idleLimit, authenticate: authenticate)
        identities = IdentityStore(vault: vault)
        places = PlacesMonitor(settings: settings)
        notch = NotchController(settings: settings)
        island = IslandServices(settings: settings, notch: notch)
        coordinator = UnlockCoordinator(
            settings: settings, session: session, identities: identities, history: history,
            places: places, permissions: permissions, scanner: FaceScanner()
        )
        connect()
    }

    /// Call after anything that changes what the menu bar or a status line shows.
    func statusChanged() {
        revision += 1
        onStatusChange?()
    }

    private func connect() {
        session.onChange = { [weak self] in
            self?.identities.reload()
            self?.coordinator.settingsChanged()
            self?.statusChanged()
            self?.updateIfGood()
        }
        settings.onChange = { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        places.onChange = { [weak self] in self?.coordinator.placesChanged() }
        notch.onRetry = { [weak self] in self?.coordinator.retry() }
        coordinator.onPhase = { [weak self] in
            self?.notch.show($0)
            self?.statusChanged()
        }
        coordinator.onRoomDark = { [weak self] in
            guard let self else { return }
            edgeLight.show(brightness: settings.values.edgeLightBrightness, onLockScreen: coordinator.isLocked)
        }
        coordinator.onScanEnded = { [weak self] in self?.edgeLight.hide() }
        coordinator.onLockChange = { [weak self] locked in
            self?.notch.setLocked(locked)
            self?.island.setLocked(locked)
            self?.edgeLight.setOnLockScreen(locked)
            if !locked {
                self?.permissions.refresh()
                self?.checkForUpdateIfDue()
                Task { [weak self] in
                    // Not in the first moment, while the unlock itself is still being judged.
                    try? await Task.sleep(for: .seconds(10))
                    self?.updateIfGood(hasJustUnlocked: true)
                }
            }
            self?.statusChanged()
        }
        updates.isScreenLocked = { [weak self] in self?.coordinator.isLocked ?? false }
        updates.onFound = { [weak self] in self?.updateIfGood() }
        coordinator.onPasswordRejected = { [weak self] in self?.onNeedsPassword?() }
    }

    func start() {
        applyAppearance()
        coordinator.start()
        schedulePauseEnd()
        island.update()
        greetAfterUpdate()
        checkForUpdateIfDue()
        guard settings.values.onboardingComplete else { return }
        Task {
            // Loaded ahead of time so the first scan doesn't wait for it.
            _ = try? await coordinator.scanner.loadModel()
        }
        if settings.values.authorizeAtLaunch { authorize() }
    }

    // MARK: Updates

    private func checkForUpdateIfDue() { updates.checkIfDue(enabled: settings.values.checkForUpdates || settings.values.updatesAutomatically) }

    /// Installs a waiting update by itself, if you want that and nothing is in the way.
    private func updateIfGood(hasJustUnlocked: Bool = false) {
        guard settings.values.updatesAutomatically, case .available = updates.state else { return }
        let hasWindow = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
        guard UpdateMoment.isGood(
            isLocked: coordinator.isLocked, hasSession: session.isAuthorized, isBusy: session.isAuthorizing || coordinator.isTesting || island.isBusy || hasWindow,
            hasJustUnlocked: hasJustUnlocked, waited: updates.foundAt.map { Date().timeIntervalSince($0) } ?? 0
        ) else { return }
        Task { await updates.install() }
    }

    /// After an update: says so in the notch, and asks once about doing it automatically.
    private func greetAfterUpdate() {
        let last = defaults.string(forKey: Self.lastVersionKey), now = updates.version
        guard last != now else { return }
        defaults.set(now, forKey: Self.lastVersionKey)
        // Versions before 1.5 didn't write this down.
        guard settings.values.onboardingComplete else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            notch.post(IslandNotice(kind: .update, title: "Glance Updated", detail: now, symbol: "checkmark.circle.fill", tint: .green), for: 4)
            guard updates.isAvailable, !settings.values.updatesAutomatically, !settings.values.wasAskedAboutUpdates else { return }
            // One question at a time.
            for _ in 0..<120 where session.isAuthorizing || coordinator.isLocked { try? await Task.sleep(for: .seconds(1)) }
            if !session.isAuthorizing, !coordinator.isLocked { onAskAboutUpdates?() }
        }
    }

    private func settingsChanged(from old: Preferences, to new: Preferences) {
        coordinator.settingsChanged()
        if old.appearance != new.appearance { applyAppearance() }
        if old.placesEnabled != new.placesEnabled || old.places != new.places { places.configure() }
        if old.pause != new.pause { schedulePauseEnd() }
        if !old.updatesAutomatically, new.updatesAutomatically {
            checkForUpdateIfDue()
            updateIfGood()
        }
        if old.showNotch, !new.showNotch { notch.show(.hidden) }
        if old.island != new.island || old.notchStyle != new.notchStyle || old.notchSize != new.notchSize { island.update() }
        statusChanged()
    }

    private func applyAppearance() {
        NSApp.appearance = switch settings.values.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Session

    func authorize() {
        Task {
            do { try await session.authorize(reason: "turn on face unlock") } catch KeyStoreError.cancelled {} catch {
                alert = error.localizedDescription
            }
        }
    }

    func pause(_ state: PauseState) { settings.values.pause = state }

    /// The menu bar icon should change back by itself. One wake-up, only while a timed pause is on.
    private func schedulePauseEnd() {
        resumeTimer?.cancel()
        guard case .pausedUntil(let date) = settings.values.pause else { return }
        resumeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)), tolerance: .seconds(5))
            guard let self, !Task.isCancelled, case .pausedUntil(let end) = settings.values.pause, end <= Date() else { return }
            settings.values.pause = .active
        }
    }

    // MARK: Password

    enum PasswordResult: Equatable { case stored, incorrect, failed(String) }

    /// Checks the password with macOS before storing it, so a typo can't turn
    /// into a wrong password typed at the lock screen.
    func storePassword(_ password: SecretBuffer) async -> PasswordResult {
        defer { password.wipe() }
        guard session.validate() else { return .failed("Authorize Glance first.") }
        guard SecretKeystrokes(password) != nil else { return .failed("Type your Mac password.") }
        // Every wrong guess counts against macOS's own limits too.
        let now = MonotonicClock.now()
        wrongPasswords.removeAll { now - $0 > 60 }
        guard wrongPasswords.count < 3 else { return .failed("Too many wrong passwords. Wait a minute, then try again.") }
        switch await Task.detached(operation: { PasswordVerifier.verify(password) }).value {
        case .incorrect:
            wrongPasswords.append(MonotonicClock.now())
            return .incorrect
        case .unavailable(let reason):
            return .failed("macOS couldn't check this password, so it wasn't saved. \(reason)")
        case .correct:
            do { try vault.storePassword(password) } catch { return .failed(error.localizedDescription) }
            wrongPasswords.removeAll()
            coordinator.passwordReplaced()
            settings.values.passwordNeedsReentry = false
            statusChanged()
            return .stored
        }
    }

    func deletePassword() {
        do {
            try vault.deletePassword()
            // Not if it failed: a password known to be wrong would come back into use.
            settings.values.passwordNeedsReentry = false
        } catch { alert = error.localizedDescription }
        statusChanged()
    }

    // MARK: General

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            alert = "macOS couldn't change the login item. \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    /// Removes every file, the key and all settings.
    func eraseEverything() {
        do { try session.eraseEverything() } catch { alert = "Some data couldn't be removed. \(error.localizedDescription)" }
        history.clear()
        island.timer.cancel()
        settings.reset()
        identities.reload()
        UserDefaults.standard.removeObject(forKey: Updater.lastCheckKey)
        UserDefaults.standard.removeObject(forKey: Self.lastVersionKey)
        try? FileManager.default.removeItem(at: directory)
        statusChanged()
    }
}
