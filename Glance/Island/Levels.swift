import AppKit
import AudioToolbox
import CoreAudio
import GlanceCore

/// A level the keyboard can change: sound, display brightness or keyboard light.
protocol LevelControl: AnyObject {
    /// `nil` when there is nothing to control, such as a monitor with a fixed volume.
    /// Then the keys go to macOS.
    func read() -> LevelReading?
    func set(_ value: Double)
}

// MARK: Sound

/// Reading and changing one property of an audio device.
private enum Audio {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ empty: T) -> T? {
        var address = address, value = empty, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    @discardableResult
    static func put<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = address, value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address, settable = DarwinBoolean(false)
        return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    static func name(of device: AudioObjectID) -> String {
        var address = address(kAudioObjectPropertyName), name: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr else { return "" }
        return name?.takeRetainedValue() as String? ?? ""
    }

    /// Calls back on the main queue until `stop` is called.
    final class Listener {
        private let object: AudioObjectID
        private var address: AudioObjectPropertyAddress
        private let block: AudioObjectPropertyListenerBlock

        init(_ selector: AudioObjectPropertySelector, of object: AudioObjectID = Audio.system, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ action: @escaping @MainActor () -> Void) {
            self.object = object
            address = Audio.address(selector, scope)
            block = { _, _ in MainActor.assumeIsolated { action() } }
            AudioObjectAddPropertyListenerBlock(object, &address, .main, block)
        }

        func stop() { AudioObjectRemovePropertyListenerBlock(object, &address, .main, block) }
    }
}

/// The current output device, through CoreAudio. Public and without a permission.
final class SoundControl: LevelControl {
    /// Another output was chosen, or headphones came or went.
    var onDeviceChange: (() -> Void)?
    /// The list of outputs changed.
    var onListChange: (() -> Void)?
    private var listeners: [Audio.Listener] = []

    private static let volume = Audio.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    private static let mute = Audio.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
    private static let defaultOutput = Audio.address(kAudioHardwarePropertyDefaultOutputDevice)

    private var device: AudioObjectID? {
        Audio.get(Audio.system, Self.defaultOutput, AudioObjectID(0)).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    func start() {
        guard listeners.isEmpty else { return }
        listeners = [
            Audio.Listener(kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.onDeviceChange?() },
            Audio.Listener(kAudioHardwarePropertyDevices) { [weak self] in self?.onListChange?() },
        ]
    }

    func stop() {
        for listener in listeners { listener.stop() }
        listeners = []
    }

    func read() -> LevelReading? {
        guard let device, Audio.isSettable(device, Self.volume), let level = Audio.get(device, Self.volume, Float32(0)) else { return nil }
        let name = Audio.name(of: device)
        return LevelReading(
            kind: .sound, value: Double(level), isMuted: Audio.get(device, Self.mute, UInt32(0)) == 1,
            symbol: OutputSymbol.name(for: name, transport: Self.transport(of: device), isHeadphoneJack: Self.usesHeadphoneJack(device)), name: name
        )
    }

    func set(_ value: Double) {
        guard let device else { return }
        Audio.put(device, Self.volume, Float32(value))
        setMuted(false)
    }

    func setMuted(_ muted: Bool) {
        guard let device, Audio.isSettable(device, Self.mute) else { return }
        Audio.put(device, Self.mute, UInt32(muted ? 1 : 0))
    }

    private static func transport(of device: AudioObjectID) -> OutputSymbol.Transport {
        switch Audio.get(device, Audio.address(kAudioDevicePropertyTransportType), UInt32(0)) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: .display
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeUSB: .usb
        default: .other
        }
    }

    /// The speakers and the headphone jack are one device with two sources on some Macs.
    private static func usesHeadphoneJack(_ device: AudioObjectID) -> Bool {
        Audio.get(device, Audio.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput), UInt32(0)) == 0x6864_706E // 'hdpn'
    }

    // MARK: Outputs

    struct Output: Equatable {
        var id: AudioObjectID
        var name: String
        var symbol: String
        var isCurrent: Bool
        var isWireless = false
    }

    /// Everything sound can go to right now. AirPlay speakers appear only once macOS uses them.
    func outputs() -> [Output] {
        var address = Audio.address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(Audio.system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(Audio.system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        let current = device
        return ids.compactMap { id in
            var streams = Audio.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), bytes: UInt32 = 0
            let canBeDefault = Audio.get(id, Audio.address(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput), UInt32(0)) == 1
            let isHidden = Audio.get(id, Audio.address(kAudioDevicePropertyIsHidden), UInt32(0)) == 1
            guard canBeDefault, !isHidden, AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0 else { return nil }
            let name = Audio.name(of: id), transport = Self.transport(of: id)
            return Output(
                id: id, name: name, symbol: OutputSymbol.name(for: name, transport: transport, isHeadphoneJack: Self.usesHeadphoneJack(id)),
                isCurrent: id == current, isWireless: transport == .bluetooth
            )
        }
    }

    func select(_ output: AudioObjectID) { Audio.put(Audio.system, Self.defaultOutput, output) }

    // MARK: The click

    private static let click = NSSound(contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff", byReference: true)

    /// Follows "Play feedback when volume is changed" in System Settings. Shift turns it around.
    static func playClick(shift: Bool) {
        guard (UserDefaults.standard.integer(forKey: "com.apple.sound.beep.feedback") == 1) != shift else { return }
        click?.stop()
        click?.play()
    }
}

// MARK: Microphone

/// Turns the current microphone off for every app, the way its own mute switch would.
///
/// This is a setting of the device, so another app could turn it on again or use another
/// microphone. It is a convenience for calls, not a guard against software. Changing
/// it needs no permission, and Glance never listens.
final class Microphone {
    /// Muted, unmuted, another one chosen, or an app began or stopped listening.
    var onChange: (() -> Void)?
    private var choice: Audio.Listener?
    private var watching: [Audio.Listener] = []
    /// What Glance has muted, to undo exactly that.
    private var muted: Set<AudioObjectID> = []
    private static let mute = Audio.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput)

    private var device: AudioObjectID? {
        Audio.get(Audio.system, Audio.address(kAudioHardwarePropertyDefaultInputDevice), AudioObjectID(0)).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    var isMutedByGlance: Bool { !muted.isEmpty }

    /// `nil` without a microphone that can be muted.
    var isMuted: Bool? {
        guard let device, Audio.isSettable(device, Self.mute) else { return nil }
        return Audio.get(device, Self.mute, UInt32(0)) == 1
    }

    /// Some app listens to it now.
    var isInUse: Bool { device.map { Audio.get($0, Audio.address(kAudioDevicePropertyDeviceIsRunningSomewhere), UInt32(0)) == 1 } ?? false }

    func start() {
        guard choice == nil else { return }
        choice = Audio.Listener(kAudioHardwarePropertyDefaultInputDevice) { [weak self] in self?.followDevice() }
        watch()
    }

    func stop() {
        choice?.stop()
        choice = nil
        for listener in watching { listener.stop() }
        watching = []
    }

    private func watch() {
        for listener in watching { listener.stop() }
        watching = []
        guard let device else { return }
        watching = [
            Audio.Listener(kAudioDevicePropertyMute, of: device, kAudioObjectPropertyScopeInput) { [weak self] in self?.onChange?() },
            Audio.Listener(kAudioDevicePropertyDeviceIsRunningSomewhere, of: device) { [weak self] in self?.onChange?() },
        ]
    }

    func setMuted(_ on: Bool) {
        guard let device else { return }
        if on {
            if Audio.put(device, Self.mute, UInt32(1)) { muted.insert(device) }
        } else {
            for id in muted.union([device]) { Audio.put(id, Self.mute, UInt32(0)) }
            muted = []
        }
        onChange?()
    }

    /// Another microphone chosen while muted is muted as well.
    private func followDevice() {
        if !muted.isEmpty, let device, Audio.put(device, Self.mute, UInt32(1)) { muted.insert(device) }
        watch()
        onChange?()
    }

    /// Quitting mustn't leave you muted with the switch gone.
    func restore() { if !muted.isEmpty { setMuted(false) } }
}

// MARK: Display

/// Display brightness. The functions are private, from `DisplayServices`. If they are
/// missing, the brightness keys stay with macOS.
final class DisplayControl: LevelControl {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool

    private let getBrightness: Get, setBrightness: Set, canChange: CanChange

    init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let get = dlsym(library, "DisplayServicesGetBrightness"), let set = dlsym(library, "DisplayServicesSetBrightness"),
              let can = dlsym(library, "DisplayServicesCanChangeBrightness")
        else { return nil }
        getBrightness = unsafeBitCast(get, to: Get.self)
        setBrightness = unsafeBitCast(set, to: Set.self)
        canChange = unsafeBitCast(can, to: CanChange.self)
    }

    /// The built-in display if it is on, otherwise the main one if macOS can dim it.
    var target: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        let active = ids.prefix(Int(count))
        return (active.filter { CGDisplayIsBuiltin($0) != 0 } + [CGMainDisplayID()]).first { canChange($0) }
    }

    func read() -> LevelReading? {
        var level: Float = 0
        guard let target, getBrightness(target, &level) == 0 else { return nil }
        return LevelReading(kind: .display, value: Double(level))
    }

    func set(_ value: Double) { if let target { _ = setBrightness(target, Float(value)) } }
}

// MARK: Keyboard

/// The light under the keys, through the private `KeyboardBrightnessClient`.
final class KeyboardControl: LevelControl {
    private typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias Set = @convention(c) (AnyObject, Selector, Float, Int32, ObjCBool, UInt64) -> ObjCBool
    private static let getter = NSSelectorFromString("brightnessForKeyboard:")
    private static let setter = NSSelectorFromString("setBrightness:fadeSpeed:commit:forKeyboard:")

    private let client: NSObject
    private let keyboard: UInt64

    init?() {
        let list = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = type.init()
        guard [list, Self.getter, Self.setter].allSatisfy(client.responds(to:)),
              let ids = client.perform(list)?.takeRetainedValue() as? [NSNumber], let first = ids.first else { return nil }
        self.client = client
        keyboard = first.uint64Value
    }

    func read() -> LevelReading? {
        let level = unsafeBitCast(client.method(for: Self.getter), to: Get.self)(client, Self.getter, keyboard)
        return level < 0 ? nil : LevelReading(kind: .keyboard, value: Double(level))
    }

    func set(_ value: Double) {
        _ = unsafeBitCast(client.method(for: Self.setter), to: Set.self)(client, Self.setter, Float(value), 150, true, keyboard)
    }
}
