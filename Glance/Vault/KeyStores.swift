import CryptoKit
import Foundation
import GlanceCore
import LocalAuthentication
import Security

// Where the 256-bit session key lives. Both stores below make macOS itself
// demand Touch ID (or the Mac password) before the key can be used.
//
//  - KeychainKeyStore: the key is a data-protection Keychain item with
//    `.userPresence`. macOS only allows this for apps signed with a developer
//    certificate, because the item is tied to a keychain access group.
//  - SecureEnclaveKeyStore: for locally built, ad-hoc signed copies, where that
//    Keychain returns errSecMissingEntitlement (-34018). The key is encrypted to
//    a Secure Enclave private key that itself requires `.userPresence`.
//
// There is deliberately no third, unprotected fallback.

nonisolated enum KeyStoreError: LocalizedError {
    case unavailable, status(OSStatus), cancelled, accessControl, damaged

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "This Mac has no Secure Enclave, and this copy of Glance isn't signed with a developer certificate, so the encryption key can't be protected. Use a signed build."
        case .status(let status):
            "Keychain error: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))"
        case .cancelled: "Authentication was cancelled."
        case .accessControl: "Couldn't require Touch ID for the encryption key."
        case .damaged: "The protected key is damaged. Erase Glance's data and set it up again."
        }
    }
}

nonisolated enum KeyStores {
    static func preferred(directory: URL) -> any SessionKeyStore {
        // Never prefer a key file here: any program running as the user can write one
        // holding a key it knows, while it can't touch this app's Keychain item.
        if KeychainKeyStore.isEntitled { return KeychainKeyStore() }
        let enclave = SecureEnclaveKeyStore(file: directory.appending(path: "session-key.sealed"))
        return SecureEnclave.isAvailable ? enclave : UnavailableKeyStore()
    }

    fileprivate static func accessControl(_ flags: SecAccessControlCreateFlags) throws -> SecAccessControl {
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else {
            throw KeyStoreError.accessControl
        }
        return control
    }
}

nonisolated struct KeychainKeyStore: SessionKeyStore {
    let name = "Keychain (Touch ID protected)"
    private static let service = "Glance session key"

    static var isEntitled: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) != nil
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: "v1",
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func hasKey() -> Bool {
        // Any lookup of a protected item prompts unless interaction is forbidden;
        // "interaction not allowed" then means "it exists".
        let silent = LAContext()
        silent.interactionNotAllowed = true
        var q = query
        q[kSecUseAuthenticationContext as String] = silent
        q[kSecReturnData as String] = true
        return SecItemCopyMatching(q as CFDictionary, nil) != errSecItemNotFound
    }

    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        var q = query
        q[kSecAttrAccessControl as String] = try KeyStores.accessControl(.userPresence)
        let raw = key.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress, length: $0.count) }
        defer { raw.resetBytes(in: NSRange(location: 0, length: raw.length)) }
        q[kSecValueData as String] = raw
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError.status(status) }
        return key
    }

    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey {
        var q = query
        q[kSecUseAuthenticationContext as String] = context
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        switch status {
        case errSecSuccess: break
        case errSecUserCanceled, errSecAuthFailed: throw KeyStoreError.cancelled
        case errSecItemNotFound: throw VaultError.keyMissing
        default: throw KeyStoreError.status(status)
        }
        guard let raw = item as? NSData, raw.length == 32 else { throw KeyStoreError.damaged }
        // Overwritten in place. Wiping a Swift `Data` would only wipe a copy of it.
        defer { _ = memset_s(UnsafeMutableRawPointer(mutating: raw.bytes), raw.length, 0, raw.length) }
        return SymmetricKey(data: UnsafeRawBufferPointer(start: raw.bytes, count: raw.length))
    }

    func deleteKey() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError.status(status) }
    }
}

nonisolated struct SecureEnclaveKeyStore: SessionKeyStore {
    let name = "Secure Enclave (Touch ID protected)"
    let file: URL

    /// Useless without this Mac's Secure Enclave and the user's presence.
    private struct Envelope: Codable {
        let enclaveKey: Data
        let ephemeralPublicKey: Data
        let sealedKey: Data
    }

    func hasKey() -> Bool { FileManager.default.fileExists(atPath: file.path) }

    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey {
        let control = try KeyStores.accessControl([.privateKeyUsage, .userPresence])
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: control)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let sessionKey = SymmetricKey(size: .bits256)
        let wrapping = Self.wrappingKey(try ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey))
        let sealed = try sessionKey.withUnsafeBytes { try AES.GCM.seal($0, using: wrapping).combined }
        guard let sealed else { throw KeyStoreError.damaged }
        let envelope = Envelope(
            enclaveKey: enclaveKey.dataRepresentation,
            ephemeralPublicKey: ephemeral.publicKey.rawRepresentation, sealedKey: sealed
        )
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(envelope).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return sessionKey
    }

    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey {
        guard let data = try? Data(contentsOf: file) else { throw VaultError.keyMissing }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw KeyStoreError.damaged }
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(
            dataRepresentation: envelope.enclaveKey, authenticationContext: context
        )
        let ephemeral = try P256.KeyAgreement.PublicKey(rawRepresentation: envelope.ephemeralPublicKey)
        // The Secure Enclave refuses this step without user presence.
        let wrapping = Self.wrappingKey(try enclaveKey.sharedSecretFromKeyAgreement(with: ephemeral))
        var raw = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.sealedKey), using: wrapping)
        defer { raw.resetBytes(in: 0..<raw.count) }
        guard raw.count == 32 else { throw KeyStoreError.damaged }
        return SymmetricKey(data: raw)
    }

    func deleteKey() throws {
        guard hasKey() else { return }
        try FileManager.default.removeItem(at: file)
    }

    private static func wrappingKey(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(), sharedInfo: Data("glance.session-key.v1".utf8), outputByteCount: 32
        )
    }
}

/// Refuses everything: setting up is impossible rather than insecure.
nonisolated struct UnavailableKeyStore: SessionKeyStore {
    let name = "Unavailable"
    func hasKey() -> Bool { false }
    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey { throw KeyStoreError.unavailable }
    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey { throw KeyStoreError.unavailable }
    func deleteKey() throws {}
}
