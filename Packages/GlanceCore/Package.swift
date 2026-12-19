// swift-tools-version: 6.2
import PackageDescription

// GlanceCore holds every decision the app makes (matching, liveness, session,
// cooldown, gates) with no camera, UI, Keychain or event-tap code, so all of it
// can be unit-tested without hardware.
let package = Package(
    name: "GlanceCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "GlanceCore", targets: ["GlanceCore"])],
    targets: [
        .target(name: "GlanceCore"),
        .testTarget(name: "GlanceCoreTests", dependencies: ["GlanceCore"]),
    ],
    swiftLanguageModes: [.v6]
)
