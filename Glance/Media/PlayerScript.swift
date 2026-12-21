import AppKit
import GlanceCore

/// Shuffle, repeat and favorite for Spotify and Music, which don't take these commands
/// like the others.
///
/// They offer them to scripts. macOS asks once whether Glance may control the app, when you
/// press the button for the first time. Everything else works without that permission.
/// Spotify lets scripts read its favorites but not change them, so that one is missing.
nonisolated struct PlayerScript: Sendable {
    let bundleID: String
    private let read: String, change: String

    init?(bundleID: String, option: PlayerOption) {
        func flip(_ property: String) -> String { "set \(property) to not \(property)" }
        switch (bundleID, option) {
        case ("com.spotify.client", .shuffle): (read, change) = ("shuffling", flip("shuffling"))
        case ("com.spotify.client", .repeats): (read, change) = ("repeating", flip("repeating"))
        case ("com.apple.Music", .shuffle): (read, change) = ("shuffle enabled", flip("shuffle enabled"))
        case ("com.apple.Music", .repeats):
            read = "(song repeat as text)"
            change = "if song repeat is off then\nset song repeat to all\nelse if song repeat is all then\nset song repeat to one\nelse\nset song repeat to off\nend if"
        case ("com.apple.Music", .favorite): (read, change) = ("favorited of current track", flip("favorited of current track"))
        default: return nil
        }
        self.bundleID = bundleID
    }

    /// The new state, or `nil` if it wasn't allowed or didn't work.
    func press() async -> PlayerOption.State? { await run("\(change)\nreturn \(read)", asks: true) }

    /// Never brings up the question.
    func state() async -> PlayerOption.State? { await run("return \(read)", asks: false) }

    @concurrent private func run(_ body: String, asks: Bool) async -> PlayerOption.State? {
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
        return process.terminationStatus == 0 ? PlayerOption.State(script: answer) : nil
    }
}
