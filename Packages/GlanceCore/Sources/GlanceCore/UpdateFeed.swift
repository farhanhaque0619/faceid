import CryptoKit
import Foundation

/// What a release says about itself.
public struct UpdateManifest: Codable, Sendable, Equatable {
    public var bundleID: String
    public var version: String
    public var minimumSystem: String
    /// The zipped app.
    public var archive: URL
    public var size: Int
    public var sha256: String
    /// For people, if installing from inside the app doesn't work out.
    public var page: URL

    public init(bundleID: String, version: String, minimumSystem: String, archive: URL, size: Int, sha256: String, page: URL) {
        self.bundleID = bundleID
        self.version = version
        self.minimumSystem = minimumSystem
        self.archive = archive
        self.size = size
        self.sha256 = sha256
        self.page = page
    }
}

/// The file an update check downloads: a manifest, and the publisher's signature
/// over it. Where the file comes from isn't trusted, so whoever controls the
/// download server still can't make Glance install anything.
public struct SignedUpdate: Codable, Sendable {
    public enum Problem: Error, Equatable { case malformed, notSigned }

    /// JSON text. It is checked exactly as it arrived, before anything in it is read.
    let manifest: String
    let signature: Data

    /// Keeps a signature made for something else from passing as one for an update.
    private static func message(_ manifest: String) -> Data { Data("glance-update-1\n\(manifest)".utf8) }

    public init(_ manifest: UpdateManifest, key: Curve25519.Signing.PrivateKey) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.manifest = String(decoding: try encoder.encode(manifest), as: UTF8.self)
        signature = try key.signature(for: Self.message(self.manifest))
    }

    public static func open(_ data: Data, publicKey: Data) throws -> UpdateManifest {
        guard data.count < 100_000, let signed = try? JSONDecoder().decode(SignedUpdate.self, from: data) else { throw Problem.malformed }
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signed.signature, for: message(signed.manifest))
        else { throw Problem.notSigned }
        guard let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: Data(signed.manifest.utf8)) else { throw Problem.malformed }
        return manifest
    }
}

public enum UpdatePolicy {
    public static let sizeLimit = 300_000_000

    public enum Decision: Equatable, Sendable {
        case upToDate, install
        /// Newer, but this Mac's macOS is too old for it.
        case needsSystem(String)
        /// Signed, yet not an update for this app.
        case refuse
    }

    public static func decide(_ update: UpdateManifest, bundleID: String, version: String, system: String) -> Decision {
        guard update.bundleID == bundleID, parts(update.version) != nil, parts(update.minimumSystem) != nil,
              update.archive.scheme == "https", update.page.scheme == "https",
              (1...sizeLimit).contains(update.size), update.sha256.count == 64
        else { return .refuse }
        // Never the same version or an older one, which may have a bug that was fixed since.
        guard isNewer(update.version, than: version) else { return .upToDate }
        return isNewer(update.minimumSystem, than: system) ? .needsSystem(update.minimumSystem) : .install
    }

    /// Numeric dotted comparison: 1.10 is newer than 1.9.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = parts(candidate), let b = parts(current) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func parts(_ version: String) -> [Int]? {
        let pieces = version.split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        return pieces.contains(nil) || pieces.isEmpty ? nil : pieces.compactMap { $0 }
    }
}

/// When an update may install by itself. Reopening Glance ends the Touch ID session, and
/// with it face unlock until the next Touch ID, so it waits for a moment when that costs
/// nothing, and in the end for one when you are there to answer.
public enum UpdateMoment {
    public static let patience: TimeInterval = 86_400

    /// `waited`: since the update was found. `hasJustUnlocked`: you are at the Mac right now.
    public static func isGood(isLocked: Bool, hasSession: Bool, isBusy: Bool, hasJustUnlocked: Bool, waited: TimeInterval) -> Bool {
        guard !isLocked, !isBusy else { return false }
        return !hasSession || (hasJustUnlocked && waited > patience)
    }
}
