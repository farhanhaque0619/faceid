// Two rules here come from the Glance reference implementation
// (https://github.com/jonnyoo/glance, MIT, (c) 2026 Jonathan Zhou): a listed
// camera may still be unusable (suspended behind a closed lid), and macOS holds
// back Continuity Camera while the Mac is locked.

import AppKit
@preconcurrency import AVFoundation

nonisolated struct CameraInfo: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isContinuity: Bool
}

nonisolated struct CameraPreference: Sendable {
    /// For the Mac's own display.
    var primaryID: String?
    /// For when the Mac's own display is off.
    var externalID: String?
}

nonisolated enum CameraCatalog {
    private static func discover() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified
        ).devices
    }

    /// Enumerating can block while Continuity Camera looks for a phone, so this is off the main actor.
    @concurrent static func list() async -> [CameraInfo] {
        discover().map { CameraInfo(id: $0.uniqueID, name: $0.localizedName, isContinuity: $0.deviceType == .continuityCamera) }
    }

    static func isUsable(_ device: AVCaptureDevice, screenLocked: Bool) -> Bool {
        device.isConnected && !device.isSuspended && !(screenLocked && device.deviceType == .continuityCamera)
    }

    /// The chosen camera if it can deliver frames right now, otherwise the one
    /// sitting with the display in use. Falls through rather than opening a dead device.
    static func resolve(_ preference: CameraPreference) -> AVCaptureDevice? {
        let locked = LockScreen.state()?.isLocked ?? true
        let builtInDisplay = isBuiltInDisplayActive
        let preferred = builtInDisplay ? [preference.primaryID] : [preference.externalID, preference.primaryID]
        for case let id? in preferred {
            if let device = AVCaptureDevice(uniqueID: id), isUsable(device, screenLocked: locked) { return device }
        }
        let usable = discover().filter { isUsable($0, screenLocked: locked) }
        let order: [AVCaptureDevice.DeviceType] = builtInDisplay
            ? [.builtInWideAngleCamera, .external, .continuityCamera] : [.external, .builtInWideAngleCamera, .continuityCamera]
        return order.lazy.compactMap { type in usable.first { $0.deviceType == type } }.first
    }

    private static var isBuiltInDisplayActive: Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success, count > 0 else { return true }
        let active = ids.prefix(Int(count))
        // A desktop Mac has no built-in display at all; its one camera setting should still apply.
        return active.contains { CGDisplayIsBuiltin($0) != 0 } || !hasBuiltInCamera
    }

    private static var hasBuiltInCamera: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) != nil
    }
}
