import CryptoKit
import Foundation
import LocalAuthentication
import os
import Testing
@testable import GlanceCore

private final class MemoryKeyStore: SessionKeyStore {
    let stored = OSAllocatedUnfairLock<SymmetricKey?>(initialState: nil)
    let name = "memory"
    func hasKey() -> Bool { stored.withLock { $0 != nil } }
    func createKey(authenticatedWith context: LAContext) throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        stored.withLock { $0 = key }
        return key
    }
    func loadKey(authenticatedWith context: LAContext) throws -> SymmetricKey {
        guard let key = stored.withLock({ $0 }) else { throw VaultError.keyMissing }
        return key
    }
    func deleteKey() throws { stored.withLock { $0 = nil } }
}

@Suite struct VaultTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "glance-tests-\(UUID().uuidString)")
    private let keys = MemoryKeyStore()

    private func unlocked() throws -> Vault {
        let vault = Vault(directory: directory, keyStore: keys)
        try vault.unlock(authenticatedWith: LAContext())
        return vault
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    @Test func passwordRoundTripsAndIsNeverPlaintextOnDisk() throws {
        defer { cleanUp() }
        let vault = try unlocked()
        let secret = "corréct-horse-🐴-battery"
        try vault.storePassword(SecretBuffer(utf8: secret))
        #expect(try vault.password().withBytes { Data($0) } == Data(secret.utf8))
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).range(of: Data("battery".utf8)) == nil)
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func nothingWorksWhileLocked() throws {
        defer { cleanUp() }
        let vault = try unlocked()
        try vault.storePassword(SecretBuffer(utf8: "pw"))
        vault.lock()
        #expect(!vault.isUnlocked)
        #expect(throws: VaultError.locked) { try vault.password() }
        #expect(throws: VaultError.locked) { try vault.storePassword(SecretBuffer(utf8: "x")) }
        #expect(throws: VaultError.locked) { try vault.storeIdentities([Make.identity(Make.embedding(1))]) }
    }

    @Test func identitiesRoundTrip() throws {
        defer { cleanUp() }
        let vault = try unlocked()
        let identity = Make.identity(Make.embedding(1))
        try vault.storeIdentities([identity])
        let loaded = try vault.identities()
        #expect(loaded.first?.id == identity.id)
        #expect(loaded.first?.samples.count == 9)
        try vault.storeIdentities([])
        #expect(!vault.hasIdentities)
    }

    @Test func tamperedOrSwappedFilesAreRefused() throws {
        defer { cleanUp() }
        let vault = try unlocked()
        try vault.storePassword(SecretBuffer(utf8: "pw"))
        try vault.storeIdentities([Make.identity(Make.embedding(1))])
        let password = directory.appending(path: "password.sealed"), identities = directory.appending(path: "identities.sealed")
        let original = try Data(contentsOf: password)

        var flipped = original
        flipped[flipped.count - 1] ^= 1
        try flipped.write(to: password)
        #expect(throws: VaultError.corrupted) { try vault.password() }

        // Valid ciphertext, wrong file.
        try original.write(to: identities)
        #expect(throws: VaultError.corrupted) { try vault.identities() }

        try Data().write(to: password)
        #expect(throws: VaultError.corrupted) { try vault.password() }
    }

    @Test func lostKeyIsReportedInsteadOfReplaced() throws {
        defer { cleanUp() }
        let vault = try unlocked()
        try vault.storePassword(SecretBuffer(utf8: "pw"))
        vault.lock()
        try keys.deleteKey()
        #expect(throws: VaultError.keyMissing) { try vault.unlock(authenticatedWith: LAContext()) }
        #expect(!keys.hasKey())
    }

    @Test func eraseRemovesEverythingEvenWhileLocked() throws {
        defer { cleanUp() }
        let vault = try unlocked()
        try vault.storePassword(SecretBuffer(utf8: "pw"))
        try vault.storeIdentities([Make.identity(Make.embedding(1))])
        vault.lock()
        try vault.eraseEverything()
        #expect(!vault.hasPassword && !vault.hasIdentities && !keys.hasKey())
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func emptyPasswordIsRefused() throws {
        defer { cleanUp() }
        #expect(throws: VaultError.emptyPassword) { try unlocked().storePassword(SecretBuffer(utf8: "")) }
    }
}

@Suite struct SecretTests {
    private func typed(_ text: String) -> String? {
        guard let keys = SecretKeystrokes(SecretBuffer(utf8: text)) else { return nil }
        var units: [UInt16] = []
        for batch in keys.batches {
            #expect(batch.count <= SecretKeystrokes.maximumBatch && !batch.isEmpty)
            keys.withBatch(batch) { units.append(contentsOf: UnsafeBufferPointer(start: $0, count: $1)) }
        }
        return String(decoding: units, as: UTF16.self)
    }

    @Test(arguments: [
        "simple", "p@ss wörd", "пароль", "密码密码", "🐴🔐👨‍👩‍👧", "~`\"'\\|<>{}€£",
        String(repeating: "a", count: 19) + "🔐tail", String(repeating: "x", count: 200),
    ])
    func everyCharacterTypesExactly(_ password: String) {
        #expect(typed(password).map { Array($0.utf16) } == Array(password.utf16))
    }

    @Test func surrogatePairsAreNeverSplit() throws {
        let keys = try #require(SecretKeystrokes(SecretBuffer(utf8: String(repeating: "a", count: 19) + "🔐b")))
        #expect(keys.batches.map(\.count) == [19, 3])
    }

    @Test func controlCharactersAndBadBytesAreRefused() {
        #expect(SecretKeystrokes(SecretBuffer(utf8: "two\nlines")) == nil)
        #expect(SecretKeystrokes(SecretBuffer(utf8: "tab\t")) == nil)
        #expect(SecretKeystrokes(SecretBuffer(utf8: "")) == nil)
        var bad = Data([0x61, 0xFF, 0xFE])
        #expect(SecretKeystrokes(SecretBuffer(consuming: &bad)) == nil)
    }

    @Test func wipingZeroesAndConsumingEmptiesTheSource() {
        var data = Data("secret".utf8)
        let buffer = SecretBuffer(consuming: &data)
        #expect(data.isEmpty)
        #expect(buffer.count == 6)
        buffer.wipe()
        #expect(buffer.withBytes { $0.allSatisfy { $0 == 0 } })
    }
}
