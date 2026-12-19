import CryptoKit
import Foundation
import Testing
@testable import GlanceCore

@Suite struct UpdateTests {
    let key = Curve25519.Signing.PrivateKey()
    var publicKey: Data { key.publicKey.rawRepresentation }

    func manifest(_ version: String = "1.2.0") -> UpdateManifest {
        UpdateManifest(
            bundleID: "dev.glance.mac", version: version, minimumSystem: "15.0", archive: URL(string: "https://example.com/a.zip")!,
            size: 1000, sha256: String(repeating: "a", count: 64), page: URL(string: "https://example.com/")!
        )
    }

    func decide(_ update: UpdateManifest, from version: String = "1.1.0", system: String = "15.2.0") -> UpdatePolicy.Decision {
        UpdatePolicy.decide(update, bundleID: "dev.glance.mac", version: version, system: system)
    }

    @Test func signedFileRoundTrips() throws {
        let file = try JSONEncoder().encode(SignedUpdate(manifest(), key: key))
        #expect(try SignedUpdate.open(file, publicKey: publicKey) == manifest())
    }

    @Test func anyChangeBreaksTheSignature() throws {
        let file = try JSONEncoder().encode(SignedUpdate(manifest(), key: key))
        let text = String(decoding: file, as: UTF8.self)
        for (old, new) in [("1.2.0", "9.9.9"), ("example.com", "examp1e.com"), ("aaaa", "bbbb"), ("1000", "1001")] {
            let changed = text.replacingOccurrences(of: old, with: new)
            #expect(changed != text)
            #expect(throws: SignedUpdate.Problem.notSigned) { try SignedUpdate.open(Data(changed.utf8), publicKey: publicKey) }
        }
    }

    @Test func anotherKeyIsRefused() throws {
        let file = try JSONEncoder().encode(SignedUpdate(manifest(), key: Curve25519.Signing.PrivateKey()))
        #expect(throws: SignedUpdate.Problem.notSigned) { try SignedUpdate.open(file, publicKey: publicKey) }
        #expect(throws: SignedUpdate.Problem.notSigned) { try SignedUpdate.open(file, publicKey: Data()) }
    }

    @Test func aSignatureMadeForSomethingElseIsRefused() throws {
        let text = String(decoding: try JSONEncoder().encode(manifest()), as: UTF8.self)
        let bare = try JSONSerialization.data(withJSONObject: [
            "manifest": text, "signature": key.signature(for: Data(text.utf8)).base64EncodedString(),
        ])
        #expect(throws: SignedUpdate.Problem.notSigned) { try SignedUpdate.open(bare, publicKey: publicKey) }
    }

    @Test(arguments: ["", "{}", "[]", "<html>Not Found</html>", #"{"version":"2.0","downloadPage":"https://example.com"}"#])
    func anythingElseIsMalformed(_ text: String) {
        #expect(throws: SignedUpdate.Problem.malformed) { try SignedUpdate.open(Data(text.utf8), publicKey: publicKey) }
    }

    @Test func onlyNewerVersionsInstall() {
        #expect(decide(manifest("1.1.1")) == .install)
        #expect(decide(manifest("1.1.0")) == .upToDate)
        #expect(decide(manifest("1.0.9")) == .upToDate, "never back to an older version")
        #expect(decide(manifest("2.0-beta")) == .refuse)
        #expect(decide(manifest("-2")) == .refuse)
    }

    @Test func wrongAppOrAddressIsRefused() {
        var other = manifest(); other.bundleID = "dev.other.app"
        #expect(decide(other) == .refuse)
        var plain = manifest(); plain.archive = URL(string: "http://example.com/a.zip")!
        #expect(decide(plain) == .refuse)
        var file = manifest(); file.page = URL(string: "file:///Applications")!
        #expect(decide(file) == .refuse)
        var huge = manifest(); huge.size = UpdatePolicy.sizeLimit + 1
        #expect(decide(huge) == .refuse)
        var empty = manifest(); empty.size = 0
        #expect(decide(empty) == .refuse)
    }

    @Test func tooOldASystemIsNamed() {
        var update = manifest(); update.minimumSystem = "16.0"
        #expect(decide(update) == .needsSystem("16.0"))
        #expect(decide(update, system: "16.0.0") == .install)
    }
}
