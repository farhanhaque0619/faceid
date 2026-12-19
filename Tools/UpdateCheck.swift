// Runs the real updater against prepared good and bad versions. No network: the
// files come from a folder. Nothing outside that folder is touched, and the app it
// replaces is a stand-in. Run by scripts/update-check.sh.
import CryptoKit
import Foundation
import GlanceCore

@main
enum UpdateCheck {
    private static let root = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
    private static let files = FileManager.default
    private static let key = Curve25519.Signing.PrivateKey()
    private static var failures = 0

    /// What the download server hands out in one scenario.
    private struct Offer {
        var zip: String
        var version = "1.1.0"
        var bundleID = "dev.glance.updatetest"
        var signer = key
        /// Changes the zip after the manifest was signed.
        var spoil: (inout Data) -> Void = { _ in }
        var breaksConnection = false
    }

    private final class Log { var relaunched: [URL] = [] }

    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        do { try await run() } catch {
            print("Couldn't run: \(error)")
            exit(1)
        }
        print(failures == 0 ? "\nAll update checks passed" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    private static func run() async throws {
        try await expect("a good update is installed and reopened", Offer(zip: "good"), installs: true)
        try await expect("the same version isn't offered", Offer(zip: "good", version: "1.0.0"))
        try await expect("an older version isn't offered", Offer(zip: "old", version: "0.9.0"))
        try await expect("an update file signed with another key is ignored", Offer(zip: "good", signer: Curve25519.Signing.PrivateKey()))
        try await expect("an update for another app is ignored", Offer(zip: "good", bundleID: "dev.other.app"))
        try await expect("one changed byte in the download", Offer(zip: "good", spoil: { $0[$0.count / 2] ^= 1 }), says: "damaged")
        try await expect("a download cut short", Offer(zip: "good", spoil: { $0.removeLast(100) }), says: "damaged")
        try await expect("a dropped connection", Offer(zip: "good", breaksConnection: true), says: "didn't finish")
        try await expect("an old version announced as a new one", Offer(zip: "old"), says: "damaged")
        try await expect("another app in the zip", Offer(zip: "other-id"), says: "damaged")
        try await expect("a link in place of the app", Offer(zip: "link"), says: "damaged")
        try await expect("an extra file beside the app", Offer(zip: "extra"), says: "damaged")
        try await expect("a file changed after signing", Offer(zip: "tampered"), says: "isn't signed")
        try await expect("another certificate with the same name", Offer(zip: "other-certificate"), says: "isn't signed")
        try await expect("an ad-hoc signature", Offer(zip: "adhoc"), says: "isn't signed")
        try await expect("no signature at all", Offer(zip: "unsigned"), says: "isn't signed")
        try await expect("the screen locking meanwhile", Offer(zip: "good"), says: "locked", locked: true)
        try await expect("a folder Glance can't write to", Offer(zip: "good"), says: "drag it", writable: false)
        try await expect("an app that was never moved out of the disk image", Offer(zip: "good"), says: "Move Glance", inside: "AppTranslocation/x")
        try await expect("an ad-hoc copy takes a properly signed update", Offer(zip: "good"), installs: true, installed: "adhoc-installed")
        try await reopens()
    }

    private static func expect(
        _ name: String, _ offer: Offer, installs: Bool = false, says: String? = nil,
        locked: Bool = false, writable: Bool = true, inside: String = "", installed: String = "installed"
    ) async throws {
        let folder = root.appending(path: "run-\(UUID().uuidString)/\(inside)", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = folder.appending(path: "Glance.app", directoryHint: .isDirectory)
        try files.copyItem(at: root.appending(path: "\(installed)/Glance.app"), to: app)
        if !writable { try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        var data = try Data(contentsOf: root.appending(path: "\(offer.zip).zip"))
        let manifest = UpdateManifest(
            bundleID: offer.bundleID, version: offer.version, minimumSystem: "15.0", archive: URL(string: "https://example.invalid/Glance.zip")!,
            size: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), page: URL(string: "https://example.invalid/")!
        )
        let feed = try JSONEncoder().encode(SignedUpdate(manifest, key: offer.signer))
        offer.spoil(&data)
        let served = data, log = Log(), before = try contents(of: app)

        let updater = Updater(source: UpdateSource(
            feed: URL(string: "https://example.invalid/update.json"), publicKey: key.publicKey.rawRepresentation, version: "1.0.0",
            bundleID: "dev.glance.updatetest", system: "15.1.0", app: app,
            fetch: { _ in feed },
            download: { _, _, destination in
                AsyncThrowingStream { events in
                    events.yield(0.5)
                    if offer.breaksConnection { return events.finish(throwing: URLError(.networkConnectionLost)) }
                    events.finish(throwing: Result { try served.write(to: destination) }.failure)
                }
            },
            relaunch: { log.relaunched.append($0) }
        ), defaults: UserDefaults(suiteName: root.appending(path: "preferences").path)!)
        updater.isScreenLocked = { locked }
        await updater.check()
        await updater.install()

        var problems: [String] = []
        let after = try contents(of: app)
        if installs {
            if log.relaunched != [app] { problems.append("didn't reopen: \(updater.state)") }
            if after == before { problems.append("the app is unchanged") }
            if version(of: app) != offer.version { problems.append("wrong version \(version(of: app) ?? "none")") }
        } else {
            if !log.relaunched.isEmpty { problems.append("reopened") }
            if after != before { problems.append("THE INSTALLED APP CHANGED") }
            if let says {
                if case .failed(let message, _) = updater.state, message.contains(says) {} else { problems.append("said \(updater.state)") }
            }
        }
        let leftovers = try files.contentsOfDirectory(atPath: folder.path).filter { $0 != "Glance.app" }
        if !leftovers.isEmpty { problems.append("left behind \(leftovers)") }
        report(name, problems)
    }

    /// The real reopening, with a stand-in app that writes a file when it starts.
    private static func reopens() async throws {
        let app = root.appending(path: "reopen/Glance.app", directoryHint: .isDirectory), proof = root.appending(path: "reopen/started")
        let old = Process()
        old.executableURL = URL(filePath: "/bin/sleep")
        old.arguments = ["1.5"]
        try old.run()
        UpdateInstaller.reopen(app, after: old.processIdentifier)
        try await Task.sleep(for: .seconds(1))
        var problems = files.fileExists(atPath: proof.path) ? ["opened while the old copy was still running"] : []
        old.waitUntilExit()
        for _ in 0..<100 where !files.fileExists(atPath: proof.path) { try await Task.sleep(for: .milliseconds(100)) }
        if !files.fileExists(atPath: proof.path) { problems.append("never opened") }
        report("the app opens again only after the old copy has quit", problems)
    }

    private static func report(_ name: String, _ problems: [String]) {
        if !problems.isEmpty { failures += 1 }
        print(problems.isEmpty ? "  ok    \(name)" : "  FAIL  \(name): \(problems.joined(separator: "; "))")
    }

    private static func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    private static func contents(of app: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try files.subpathsOfDirectory(atPath: app.path) {
            let file = app.appending(path: path)
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { result[path] = try Data(contentsOf: file) }
        }
        return result
    }
}

extension Result {
    fileprivate var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}
