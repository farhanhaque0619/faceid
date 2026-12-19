import AppKit
@preconcurrency import ApplicationServices
import AVFoundation

/// Live permission state. macOS sends no notification when these change, so it
/// is re-read whenever it matters: on activation, on menu open, before a scan.
@Observable
class Permissions {
    private(set) var camera = AVCaptureDevice.authorizationStatus(for: .video)
    private(set) var accessibility = AXIsProcessTrusted()
    @ObservationIgnored private var token: (any NSObjectProtocol)?

    init() {
        token = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    var hasCamera: Bool { camera == .authorized }
    var isReady: Bool { hasCamera && accessibility }

    func refresh() {
        let camera = AVCaptureDevice.authorizationStatus(for: .video), accessibility = AXIsProcessTrusted()
        if camera != self.camera { self.camera = camera }
        if accessibility != self.accessibility { self.accessibility = accessibility }
    }

    func requestCamera() async {
        if camera == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) } else { Self.open(.camera) }
        refresh()
    }

    /// Adds Glance to the Accessibility list and lets macOS show its own explanation.
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { Self.open(.accessibility) }
        refresh()
    }

    enum Pane: String {
        case camera = "Privacy_Camera", accessibility = "Privacy_Accessibility", location = "Privacy_LocationServices"
    }

    static func open(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") { NSWorkspace.shared.open(url) }
    }
}
