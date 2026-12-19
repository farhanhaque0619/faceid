import Foundation
import GlanceCore

/// Enrolled faces, readable only while the session is authorized. When it locks,
/// the decrypted copies here are dropped too.
@Observable
final class IdentityStore {
    private(set) var identities: [FaceIdentity] = []
    /// Set when the file exists but can't be read, so Settings can say so.
    private(set) var problem: String?
    /// Ready to match. Only enabled identities made with the current model.
    @ObservationIgnored private(set) var prepared: [PreparedIdentity] = []
    @ObservationIgnored private let vault: Vault

    init(vault: Vault) { self.vault = vault }

    /// Known even while locked.
    var exist: Bool { vault.hasIdentities }

    func reload() {
        problem = nil
        guard vault.isUnlocked else { return publish([]) }
        do { publish(try vault.identities()) } catch {
            publish([])
            problem = error.localizedDescription
        }
    }

    func save(_ identity: FaceIdentity) throws {
        var next = identities
        if let index = next.firstIndex(where: { $0.id == identity.id }) { next[index] = identity } else { next.append(identity) }
        try store(next)
    }

    func delete(_ id: UUID) throws { try store(identities.filter { $0.id != id }) }

    func recordUnlock(by id: UUID) {
        guard var identity = identities.first(where: { $0.id == id }) else { return }
        identity.lastUnlockAt = Date()
        try? save(identity)
    }

    private func store(_ next: [FaceIdentity]) throws {
        // Saving over a file that failed to open would destroy it.
        guard problem == nil else { throw VaultError.corrupted }
        try vault.storeIdentities(next)
        publish(next)
    }

    private func publish(_ next: [FaceIdentity]) {
        identities = next
        prepared = next.compactMap { PreparedIdentity($0, modelID: ArcFaceEmbedder.currentModelID) }
    }
}
