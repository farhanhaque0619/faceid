// Makes the update key, and signs the file that tells installed copies about a new
// version. Run by scripts/make-keys.sh and scripts/release.sh, never by the app.
import CryptoKit
import Foundation
import GlanceCore

@main
enum SignUpdate {
    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        func key(_ path: String) throws -> Curve25519.Signing.PrivateKey {
            let text = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw = Data(base64Encoded: text) else { throw CocoaError(.fileReadCorruptFile) }
            return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        }
        func list(_ count: Int) -> [String]? { arguments.count == count + 1 ? Array(arguments.dropFirst()) : nil }

        switch arguments.first {
        case "make-key":
            guard let path = list(1)?.first else { return usage() }
            let text = Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString() + "\n"
            // Fails rather than replacing a key that already exists.
            let file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: Data(text.utf8))
        case "public-key":
            guard let path = list(1)?.first else { return usage() }
            print(try key(path).publicKey.rawRepresentation.base64EncodedString())
        case "sign":
            guard let p = list(7), let archive = URL(string: p[5]), let page = URL(string: p[6]) else { return usage() }
            let data = try Data(contentsOf: URL(filePath: p[1]))
            let manifest = UpdateManifest(
                bundleID: p[2], version: p[3], minimumSystem: p[4], archive: archive, size: data.count,
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), page: page
            )
            let secret = try key(p[0]), signed = try SignedUpdate(manifest, key: secret)
            let file = try JSONEncoder().encode(signed)
            // Read back exactly as the app will.
            guard try SignedUpdate.open(file, publicKey: secret.publicKey.rawRepresentation) == manifest else { throw CocoaError(.coderInvalidValue) }
            print(String(decoding: file, as: UTF8.self))
        default: usage()
        }
    }

    private static func usage() {
        print("""
        sign-update make-key <file>
        sign-update public-key <file>
        sign-update sign <key file> <zip> <bundle id> <version> <minimum macOS> <zip address> <page address>
        """)
        exit(64)
    }
}
