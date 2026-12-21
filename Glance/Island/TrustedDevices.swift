import Foundation
import GlanceCore
import os

/// The exact battery of an iPhone or iPad that trusts this Mac: connected by cable, or
/// over Wi-Fi if you turned on "Show this iPhone when on Wi-Fi" in Finder.
///
/// This is the way Finder reads it, through the private `MobileDevice` framework. Glance
/// asks for the battery, the name and the model and changes nothing. A device that
/// doesn't trust the Mac is left alone, so this never brings up the question on it.
final class TrustedDevices {
    var onChange: (([DeviceBattery]) -> Void)?
    private var reader: Reader?

    func start() {
        guard reader == nil else { return }
        reader = Reader { [weak self] in self?.onChange?($0) }
    }

    func stop() {
        reader?.stop()
        reader = nil
    }

    /// Answers through `onChange` a moment later.
    func refresh() { reader?.refresh() }
}

private typealias Device = UnsafeMutableRawPointer

/// The functions used, all found by name. Without any one of them there is no reader.
nonisolated private struct MobileDevice: @unchecked Sendable {
    typealias Call = @convention(c) (Device) -> Int32
    typealias Changed = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    typealias Subscribe = @convention(c) (Changed, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    typealias Copy = @convention(c) (Device, CFString?, CFString?) -> Unmanaged<CFTypeRef>?

    let connect: Call, isPaired: Call, validate: Call, start: Call, stop: Call, disconnect: Call
    let copy: Copy
    let subscribe: Subscribe, unsubscribe: Call

    static let shared: MobileDevice? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice", RTLD_NOW) else { return nil }
        func find<T>(_ name: String, _ type: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: type) } }
        guard let connect = find("AMDeviceConnect", Call.self), let isPaired = find("AMDeviceIsPaired", Call.self), let validate = find("AMDeviceValidatePairing", Call.self),
              let start = find("AMDeviceStartSession", Call.self), let stop = find("AMDeviceStopSession", Call.self), let disconnect = find("AMDeviceDisconnect", Call.self),
              let copy = find("AMDeviceCopyValue", Copy.self), let subscribe = find("AMDeviceNotificationSubscribe", Subscribe.self),
              let unsubscribe = find("AMDeviceNotificationUnsubscribe", Call.self) else { return nil }
        return MobileDevice(connect: connect, isPaired: isPaired, validate: validate, start: start, stop: stop, disconnect: disconnect, copy: copy, subscribe: subscribe, unsubscribe: unsubscribe)
    }()

    /// Takes about 0.15 s by cable, so never on the main thread.
    func battery(of device: Device) -> DeviceBattery? {
        guard connect(device) == 0 else { return nil }
        defer { _ = disconnect(device) }
        // Only what is trusted already.
        guard isPaired(device) == 1, validate(device) == 0, start(device) == 0 else { return nil }
        defer { _ = stop(device) }
        func value(_ domain: String?, _ key: String?) -> Any? { copy(device, domain as CFString?, key as CFString?)?.takeRetainedValue() }
        guard let battery = value("com.apple.mobile.battery", nil) as? [String: Any], let level = battery["BatteryCurrentCapacity"] as? Int else { return nil }
        return DeviceBattery(
            phone: value(nil, "DeviceName") as? String ?? "", model: value(nil, "ProductType") as? String ?? "", percentage: level,
            isCharging: battery["BatteryIsCharging"] as? Bool ?? false, isRough: false
        )
    }
}

/// Hears about devices on the main thread and asks them on a queue of its own.
private final class Reader {
    /// Pointers go to the queue and back; the retained objects behind them don't change.
    nonisolated private struct Entry: @unchecked Sendable {
        let object: AnyObject
        var device: Device { Unmanaged.passUnretained(object).toOpaque() }
    }

    private let library: MobileDevice
    private let onFound: ([DeviceBattery]) -> Void
    private var subscription: UnsafeMutableRawPointer?
    private var devices: [Entry] = []
    private let queue = DispatchQueue(label: "Glance trusted devices", qos: .utility)
    private var isAsking = false, isStopped = false

    init?(onFound: @escaping ([DeviceBattery]) -> Void) {
        guard let library = MobileDevice.shared else { return nil }
        self.library = library
        self.onFound = onFound
        let error = library.subscribe({ info, context in
            guard let info, let context else { return }
            // A device and what happened to it: 1 it came, 2 it went.
            let device = info.load(as: Device?.self), event = info.load(fromByteOffset: MemoryLayout<Device?>.size, as: UInt32.self)
            guard let device else { return }
            let entry = Entry(object: Unmanaged<AnyObject>.fromOpaque(device).takeUnretainedValue()), reader = Unmanaged<Reader>.fromOpaque(context).takeUnretainedValue()
            // It comes on the thread that subscribed. Should that ever change, this mustn't end the app.
            guard Thread.isMainThread else { return DispatchQueue.main.async { MainActor.assumeIsolated { reader.changed(entry, event) } } }
            MainActor.assumeIsolated { reader.changed(entry, event) }
        }, 0, 0, Unmanaged.passUnretained(self).toOpaque(), &subscription)
        guard error == 0 else { return nil }
    }

    func stop() {
        isStopped = true
        if let subscription { _ = library.unsubscribe(subscription) }
        subscription = nil
        devices = []
    }

    private func changed(_ entry: Entry, _ event: UInt32) {
        guard !isStopped else { return }
        // One device can be there twice, by cable and over Wi-Fi.
        devices.removeAll { $0.device == entry.device }
        if event == 1 { devices.append(entry) }
        refresh()
    }

    func refresh() {
        guard !isAsking, !isStopped else { return }
        guard !devices.isEmpty else { return onFound([]) }
        isAsking = true
        let asked = devices, library = library
        queue.async { [weak self] in
            var found: [String: DeviceBattery] = [:]
            for entry in asked { if let battery = library.battery(of: entry.device) { found[battery.id] = battery } }
            let list = Array(found.values)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isStopped else { return }
                    self.isAsking = false
                    self.onFound(list)
                    // Something came or went meanwhile.
                    if self.devices.map(\.device) != asked.map(\.device) { self.refresh() }
                }
            }
        }
    }
}
