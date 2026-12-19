import CryptoKit
import Foundation
import LocalAuthentication
import os

/// Holds the 256-bit key that everything is encrypted with. Implementations must
/// require user presence (Touch ID or the Mac password) to hand the key over.
public protocol SessionKeyStore: Sendable {
    var name: String { get }
    /// Must answer without prompting the user.
    func hasKey() -> Bool
    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey
    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey
    func deleteKey() throws
}

public enum VaultError: LocalizedError, Equatable {
    case locked, notFound, corrupted, keyMissing, emptyPassword

    public var errorDescription: String? {
        switch self {
        case .locked: "The session is locked. Authorize with Touch ID first."
        case .notFound: "Nothing is stored yet."
        case .corrupted: "The stored data is damaged and can't be read. Set it up again."
        case .keyMissing: "The encryption key for this data isn't on this Mac, for example after a migration. Erase Glance's data and set it up again."
        case .emptyPassword: "The password is empty."
        }
    }
}

/// Encrypted storage for embeddings and the Mac password.
///
/// On disk there is only AES-GCM ciphertext. The key is in memory only between
/// `unlock` and `lock`; while locked, nothing here can be read, even by this app.
public final class Vault: Sendable {
    private enum Item: String, CaseIterable {
        case password = "password.sealed"
        case identities = "identities.sealed"

        /// Authenticated with the ciphertext, so one file can't be swapped for the other.
        var label: Data { Data("glance.v1.\(rawValue)".utf8) }
    }

    private let directory: URL
    private let keyStore: any SessionKeyStore
    private let key = OSAllocatedUnfairLock<SymmetricKey?>(initialState: nil)

    public init(directory: URL, keyStore: any SessionKeyStore) {
        self.directory = directory
        self.keyStore = keyStore
    }

    public var keyStoreName: String { keyStore.name }
    public var isUnlocked: Bool { key.withLock { $0 != nil } }
    public var hasPassword: Bool { exists(.password) }
    public var hasIdentities: Bool { exists(.identities) }

    // MARK: Session

    /// `context` must already be authenticated; this never shows a prompt of its own.
    public func unlock(authenticatedWith context: LAContext) throws {
        if keyStore.hasKey() {
            let loaded = try keyStore.loadKey(authenticatedWith: context)
            key.withLock { $0 = loaded }
        } else {
            // Making a new key while old ciphertext exists would orphan it silently.
            guard !hasPassword, !hasIdentities else { throw VaultError.keyMissing }
            _ = try keyStore.createKey(authenticatedWith: context)
            // Read it back through the protected path: proves it can be recovered next launch.
            let loaded = try keyStore.loadKey(authenticatedWith: context)
            key.withLock { $0 = loaded }
        }
    }

    public func lock() { key.withLock { $0 = nil } }

    // MARK: Password

    public func storePassword(_ password: SecretBuffer) throws {
        guard !password.isEmpty else { throw VaultError.emptyPassword }
        try password.withBytes { try write($0, as: .password) }
    }

    /// The caller owns the plaintext and should `wipe()` it as soon as possible.
    public func password() throws -> SecretBuffer {
        var plaintext = try read(.password)
        return SecretBuffer(consuming: &plaintext)
    }

    public func deletePassword() throws { try delete(.password) }

    // MARK: Identities

    public func storeIdentities(_ identities: [FaceIdentity]) throws {
        if identities.isEmpty { return try delete(.identities) }
        try write(JSONEncoder().encode(identities), as: .identities)
    }

    public func identities() throws -> [FaceIdentity] {
        guard hasIdentities else { return [] }
        do { return try JSONDecoder().decode([FaceIdentity].self, from: read(.identities)) }
        catch let error as VaultError { throw error }
        catch { throw VaultError.corrupted }
    }

    // MARK: Erase

    /// Removes ciphertext and key. Works while locked, because being unable to
    /// read the data is exactly when someone needs this.
    public func eraseEverything() throws {
        lock()
        var firstError: (any Error)?
        for item in Item.allCases {
            do { try delete(item) } catch { firstError = firstError ?? error }
        }
        do { try keyStore.deleteKey() } catch { firstError = firstError ?? error }
        if let firstError { throw firstError }
    }

    // MARK: Files

    private func url(_ item: Item) -> URL { directory.appending(path: item.rawValue) }
    private func exists(_ item: Item) -> Bool { FileManager.default.fileExists(atPath: url(item).path) }

    private func write(_ plaintext: some DataProtocol, as item: Item) throws {
        guard let key = key.withLock({ $0 }) else { throw VaultError.locked }
        guard let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: item.label).combined else {
            throw VaultError.corrupted
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var target = url(item)
        try sealed.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        // The key never leaves this Mac, so a backed-up copy could never be opened anyway.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private func read(_ item: Item) throws -> Data {
        guard let key = key.withLock({ $0 }) else { throw VaultError.locked }
        guard exists(item) else { throw VaultError.notFound }
        do {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url(item)))
            return try AES.GCM.open(box, using: key, authenticating: item.label)
        } catch {
            throw VaultError.corrupted
        }
    }

    private func delete(_ item: Item) throws {
        guard exists(item) else { return }
        try FileManager.default.removeItem(at: url(item))
    }
}
