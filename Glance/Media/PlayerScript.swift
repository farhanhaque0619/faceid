import AppKit

/// Shuffle for Spotify and Music, which don't take that command like the others.
///
/// They offer it to scripts. macOS asks once whether Glance may control the app, when you
/// press shuffle for the first time. Everything else works without that permission.
nonisolated struct PlayerScript: Sendable {
    let bundleID: String
    private let property: String

    init?(bundleID: String) {
        switch bundleID {
        case "com.spotify.client": property = "shuffling"
        case "com.apple.Music": property = "shuffle enabled"
        default: return nil
        }
        self.bundleID = bundleID
    }

    /// The new state, or `nil` if it wasn't allowed or didn't work.
    func toggleShuffle() async -> Bool? { await run("set \(property) to not \(property)\nreturn \(property)", asks: true) }

    /// Never brings up the question.
    func shuffles() async -> Bool? { await run("return \(property)", asks: false) }

    @concurrent private func run(_ body: String, asks: Bool) async -> Bool? {
        // Addressing an app that isn't running would start it.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return nil }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let address = target.aeDesc, AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, asks) == noErr else { return nil }
        // A process of its own, because running scripts inside the app would block its main thread.
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", "with timeout of 3 seconds\ntell application id \"\(bundleID)\"\n\(body)\nend tell\nend timeout"]
        process.environment = [:]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let answer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return process.terminationStatus == 0 ? Bool(answer) : nil
    }
}
