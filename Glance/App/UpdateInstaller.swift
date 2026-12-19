import CryptoKit
import Foundation
import GlanceCore
import Security

/// Checks a downloaded version and puts it in place of the running one.
///
/// Order matters: nothing is unpacked before its checksum matches the signed
/// manifest, and the installed app isn't touched before the new one has passed every
/// check. The swap itself either happens completely or not at all.
nonisolated struct UpdateInstaller {
    enum Problem: Error {
        case damaged, notGlance, locked, misplaced, notAllowed

        var message: String {
            switch self {
            case .damaged: "The download was damaged or changed on the way. Glance wasn't changed."
            case .notGlance: "The download isn't signed by the maker of this copy of Glance, so it wasn't installed."
            case .locked: "The screen locked before the update was ready. Try again now."
            case .misplaced: "Move Glance to the Applications folder first, then try again."
            case .notAllowed: "macOS didn't let Glance replace itself. Download the new version and drag it to Applications."
            }
        }
    }

    let app: URL
    /// On the same disk as the app, so that the swap is a rename and not a copy.
    private let folder: URL
    var archive: URL { folder.appending(path: "Glance.zip") }

    init(replacing app: URL) throws {
        // A freshly downloaded app that was never moved runs from a read-only copy.
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"), !app.path.hasPrefix("/Volumes/") else { throw Problem.misplaced }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path),
              let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        else { throw Problem.notAllowed }
        self.app = app
        self.folder = folder
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    /// Returns the new app once everything about it is verified.
    @concurrent func unpack(_ update: UpdateManifest) async throws -> URL {
        guard try checksum() == update.sha256 else { throw Problem.damaged }

        let unpacked = folder.appending(path: "new", directoryHint: .isDirectory)
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, unpacked.path]
        ditto.environment = [:]
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()

        let new = unpacked.appending(path: "Glance.app", directoryHint: .isDirectory)
        guard ditto.terminationStatus == 0, try FileManager.default.contentsOfDirectory(atPath: unpacked.path) == ["Glance.app"],
              try FileManager.default.attributesOfItem(atPath: new.path)[.type] as? FileAttributeType == .typeDirectory,
              let info = NSDictionary(contentsOf: new.appending(path: "Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == update.bundleID,
              // Otherwise an old version could be passed off as a new one.
              info["CFBundleShortVersionString"] as? String == update.version
        else { throw Problem.damaged }
        guard Self.isIntact(new, satisfying: try Self.identity(of: app)) else { throw Problem.notGlance }
        return new
    }

    func swap(in new: URL) throws {
        do { _ = try FileManager.default.replaceItemAt(app, withItemAt: new, options: .usingNewMetadataOnly) } catch { throw Problem.notAllowed }
    }

    /// Waits for this process to end, then opens the app again.
    static func reopen(_ app: URL, after process: Int32) {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        // The values are arguments, not part of the script.
        shell.arguments = ["-c", #"n=0; while /bin/kill -0 "$0" 2>/dev/null && [ $n -lt 100 ]; do n=$((n+1)); /bin/sleep 0.1; done; /bin/sleep 0.5; exec /usr/bin/open "$1""#, String(process), app.path]
        try? shell.run()
    }

    private func checksum() throws -> String {
        let file = try FileHandle(forReadingFrom: archive)
        defer { try? file.close() }
        var hash = SHA256()
        while let part = try file.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Code signature

    /// What macOS uses to recognize the app, and ties its permissions to. `nil` for a
    /// build with an ad-hoc signature, which has no lasting identity.
    private static func identity(of app: URL) throws -> SecRequirement? {
        var code: SecStaticCode?, info: CFDictionary?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let info = info as? [CFString: Any]
        else { throw Problem.notGlance }
        guard let certificates = info[kSecCodeInfoCertificates] as? [SecCertificate], !certificates.isEmpty else { return nil }
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else { throw Problem.notGlance }
        return requirement
    }

    private static func isIntact(_ app: URL, satisfying identity: SecRequirement?) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, identity) == errSecSuccess
    }
}
