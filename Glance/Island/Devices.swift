import AppKit
import GlanceCore
import IOKit.ps
import notify

/// Batteries of other devices, read while the island is open.
///
/// The sources are undocumented and need no permission, no account and no internet:
/// - Accessories: what macOS knows about AirPods and their case, a Magic Mouse,
///   Trackpad or Keyboard, and others that report a level over Bluetooth.
/// - An iPhone or cellular iPad nearby: the list behind Personal Hotspot in the Wi-Fi
///   menu. macOS gives the level only in steps, so it is shown as "~50%". Glance only
///   looks at the list and never turns a hotspot on.
/// - An iPhone or iPad that trusts this Mac: its exact level, see `TrustedDevices`.
/// Without them the devices are simply missing.
final class DeviceBatteries {
    var onChange: (([DeviceBattery]) -> Void)?
    private var accessories: [DeviceBattery] = [], phones: [DeviceBattery] = []
    private(set) var exact: [DeviceBattery] = []
    private var wantsPhones = false
    private var browser: PhoneBrowser?
    private let trusted: TrustedDevices

    init(trusted: TrustedDevices = TrustedDevices()) {
        self.trusted = trusted
        trusted.onChange = { [weak self] in
            self?.exact = $0
            self?.publish()
        }
    }

    /// Goes on hearing about trusted devices while the island is on. That costs nothing until one comes or goes.
    func follow(_ on: Bool) {
        if on { trusted.start() } else {
            trusted.stop()
            exact = []
        }
    }

    func start(devices: Bool, phones wantsPhones: Bool) {
        accessories = devices ? Self.readAccessories() : []
        self.wantsPhones = wantsPhones
        if wantsPhones { trusted.refresh() }
        if !wantsPhones {
            stop()
            phones = []
        }
        publish()
        guard wantsPhones, browser == nil else { return }
        var hasAnswer = false
        browser = PhoneBrowser { [weak self] found in
            guard let self, browser != nil else { return }
            hasAnswer = true
            phones = found
            publish()
        }
        // macOS answers at once if there is a phone, and may say nothing if there isn't.
        guard !phones.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !hasAnswer else { return }
            phones = []
            publish()
        }
    }

    func stop() {
        browser?.stop()
        browser = nil
    }

    private func publish() { onChange?(DeviceBattery.sorted(accessories + (wantsPhones ? DeviceBattery.merged(exact: exact, rough: phones) : []))) }

    // MARK: Accessories

    private typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private static let copy = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType").map { unsafeBitCast($0, to: CopyByType.self) }
    private static let accessoryType: Int32 = 4

    /// Tells when an accessory's battery, or its charging, changes. The names aren't documented.
    final class Listener {
        private var tokens: [Int32] = []

        init(_ action: @escaping @MainActor () -> Void) {
            for event in ["attach", "source", "timeremaining"] {
                var token: Int32 = 0
                if notify_register_dispatch("com.apple.system.accpowersources.\(event)", &token, .main, { _ in MainActor.assumeIsolated { action() } }) == NOTIFY_STATUS_OK { tokens.append(token) }
            }
        }

        func stop() {
            for token in tokens { notify_cancel(token) }
            tokens = []
        }
    }

    static func readAccessories() -> [DeviceBattery] {
        guard let info = copy?(accessoryType)?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        return DeviceBattery.joined(list.compactMap { DeviceBattery(IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] ?? [:]) })
    }
}

/// Watches the list of nearby hotspots while it exists.
private final class PhoneBrowser {
    private let session: NSObject
    private let listener: Listener

    init?(onFound: @escaping @MainActor @Sendable ([DeviceBattery]) -> Void) {
        guard dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_NOW) != nil,
              let type = NSClassFromString("SFRemoteHotspotSession") as? NSObject.Type else { return nil }
        session = type.init()
        listener = Listener { devices in Task { @MainActor in onFound(devices) } }
        for name in ["setDelegate:", "startBrowsing", "stopBrowsing"] where !session.responds(to: NSSelectorFromString(name)) { return nil }
        session.perform(NSSelectorFromString("setDelegate:"), with: listener)
        session.perform(NSSelectorFromString("startBrowsing"))
    }

    func stop() {
        session.perform(NSSelectorFromString("stopBrowsing"))
        session.perform(NSSelectorFromString("setDelegate:"), with: nil)
    }

    /// The session calls this on a queue of its own.
    nonisolated private final class Listener: NSObject, Sendable {
        let onFound: @Sendable ([DeviceBattery]) -> Void
        init(_ onFound: @escaping @Sendable ([DeviceBattery]) -> Void) { self.onFound = onFound }

        @objc(session:updatedFoundDevices:) func session(_ session: NSObject, updatedFoundDevices devices: NSObject) {
            let list = (devices as? [NSObject]) ?? (devices as? Set<NSObject>).map(Array.init) ?? []
            onFound(list.compactMap { device in
                /// Asking for a value that isn't there would end the app.
                func value(_ key: String) -> Any? { device.responds(to: NSSelectorFromString(key)) ? device.value(forKey: key) : nil }
                guard let level = value("batteryLife") as? Int else { return nil }
                return DeviceBattery(phone: value("deviceName") as? String ?? "", model: value("model") as? String ?? "", percentage: level, isRough: true)
            })
        }
    }
}
