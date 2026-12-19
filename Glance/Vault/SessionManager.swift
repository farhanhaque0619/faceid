import AppKit
import GlanceCore
import LocalAuthentication

/// Opens and closes the authorized session, and keeps the decrypted key's
/// lifetime tied to it: when the session ends, the key leaves memory.
@Observable
final class SessionManager {
    let vault: Vault
    private(set) var isAuthorized = false
    private(set) var isAuthorizing = false
    /// The stored data can't be opened on this Mac any more and has to be erased.
    private(set) var isUnreadable = false

    @ObservationIgnored private var session: AuthorizationSession
    @ObservationIgnored private let authenticate: Authenticator
    @ObservationIgnored private var expiryTimer: DispatchSourceTimer?
    @ObservationIgnored var onChange: (() -> Void)?

    /// Proves the owner is present and returns the context that proves it.
    typealias Authenticator = @MainActor (_ reason: String) async throws -> LAContext

    init(vault: Vault, idleLimit: TimeInterval?, authenticate: @escaping Authenticator = SessionManager.askOwner) {
        self.vault = vault
        self.authenticate = authenticate
        session = AuthorizationSession(idleLimit: idleLimit)
    }

    var idleLimit: TimeInterval? {
        get { session.idleLimit }
        set {
            session.idleLimit = newValue
            validate()
            scheduleExpiry()
        }
    }

    /// Shows Touch ID (or the password prompt) and opens the session.
    func authorize(reason: String) async throws {
        if validate() { return }
        guard !isAuthorizing else { return }
        isAuthorizing = true
        defer { isAuthorizing = false }

        let context = try await authenticate(reason), vault = vault
        nonisolated(unsafe) let authenticated = context
        do {
            // Off the main actor: the Secure Enclave round trip can block.
            try await Task.detached { try vault.unlock(authenticatedWith: authenticated) }.value
        } catch {
            isUnreadable = (error as? VaultError) == .keyMissing
            throw error
        }
        isUnreadable = false
        session.authorize(at: MonotonicClock.now())
        publish()
    }

    /// Touch ID, or the Mac password. The key stores demand this proof themselves,
    /// so skipping it here would only make them refuse.
    static func askOwner(reason: String) async throws -> LAContext {
        let context = LAContext()
        context.localizedReason = reason
        do { try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) } catch { throw KeyStoreError.cancelled }
        return context
    }

    /// True only if the session is open *right now*. Every use goes through
    /// here, so expiry holds even if the timer is late.
    @discardableResult
    func validate() -> Bool {
        let valid = session.isAuthorized(at: MonotonicClock.now()) && vault.isUnlocked
        if !valid, isAuthorized || vault.isUnlocked { lock() }
        return valid
    }

    /// A successful unlock restarts the idle countdown.
    func recordActivity() {
        session.recordActivity(at: MonotonicClock.now())
        scheduleExpiry()
    }

    func lock() {
        session.lock()
        vault.lock()
        publish()
    }

    func eraseEverything() throws {
        defer { lock() }
        isUnreadable = false
        try vault.eraseEverything()
    }

    private func publish() {
        isAuthorized = vault.isUnlocked
        scheduleExpiry()
        onChange?()
    }

    /// One wake-up at the deadline. Wall-clock based so time asleep counts.
    private func scheduleExpiry() {
        expiryTimer?.cancel()
        expiryTimer = nil
        guard let expiry = session.expiresAt else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + max(0, expiry - MonotonicClock.now()) + 1, leeway: .seconds(30))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.validate() { self.scheduleExpiry() }
            }
        }
        timer.resume()
        expiryTimer = timer
    }
}
