import Foundation

/// A device with a battery of its own: headphones, a mouse, an iPhone nearby.
public struct DeviceBattery: Sendable, Equatable, Identifiable {
    /// In the order they show.
    public enum Kind: Int, Sendable { case phone, tablet, headphones, chargingCase, mouse, trackpad, keyboard, other }

    public var id: String
    public var name: String
    public var kind: Kind
    public var symbol: String
    public var percentage: Int
    public var isCharging: Bool
    /// macOS only knows roughly how full it is.
    public var isRough: Bool
    public var isLow: Bool { percentage <= 20 && !isCharging }
    public var level: String { (isRough ? "~" : "") + "\(percentage)%" }

    public init(id: String, name: String, kind: Kind, symbol: String, percentage: Int, isCharging: Bool = false, isRough: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.symbol = symbol
        self.percentage = percentage
        self.isCharging = isCharging
        self.isRough = isRough
    }

    /// From one of macOS's descriptions of a power source. `nil` for the Mac's own battery.
    public init?(_ source: [String: Any]) {
        guard source["Type"] as? String == "Accessory Source", source["Is Present"] as? Bool != false, let current = source["Current Capacity"] as? Int else { return nil }
        let full = source["Max Capacity"] as? Int ?? 100
        guard full > 0, current >= 0 else { return nil }
        let category = source["Accessory Category"] as? String ?? "", fullName = source["Name"] as? String ?? ""
        let kind: Kind = switch category {
        case "Headset", "Headphone", "Speaker", "Hearing Aid": .headphones
        case "Audio Battery Case": .chargingCase
        case "Mouse": .mouse
        case "Trackpad": .trackpad
        case "Keyboard": .keyboard
        default: .other
        }
        self.init(
            id: "\(source["Accessory Identifier"] ?? source["Power Source ID"] ?? fullName).\(category)",
            name: category == "Audio Battery Case" ? "Case" : Self.short(fullName) ?? (category.isEmpty ? "Device" : category),
            kind: kind, symbol: Self.symbol(kind, fullName.lowercased(), category),
            percentage: min(100, current * 100 / full), isCharging: source["Is Charging"] as? Bool ?? false
        )
    }

    /// An iPhone or iPad. `model` is like "iPhone17,1".
    public init?(phone name: String, model: String, percentage: Int, isCharging: Bool = false, isRough: Bool) {
        guard (1...100).contains(percentage) else { return nil }
        let isTablet = model.hasPrefix("iPad")
        self.init(
            // The same for both ways to hear about it.
            id: "\(model) \(name)", name: Self.short(name) ?? (isTablet ? "iPad" : "iPhone"), kind: isTablet ? .tablet : .phone, symbol: isTablet ? "ipad" : "iphone",
            percentage: percentage, isCharging: isCharging, isRough: isRough
        )
    }

    /// An exact level is better than a rough one of the same device.
    public static func merged(exact: [DeviceBattery], rough: [DeviceBattery]) -> [DeviceBattery] { exact + rough.filter { device in !exact.contains { $0.id == device.id } } }

    /// With one AirPod in the case, macOS lists the left and the right one apart. To you they
    /// are one thing: as full as the emptier one, and charging only if both are.
    public static func joined(_ devices: [DeviceBattery]) -> [DeviceBattery] {
        devices.reduce(into: []) { all, device in
            guard let i = all.firstIndex(where: { $0.id == device.id }) else { return all.append(device) }
            all[i].percentage = min(all[i].percentage, device.percentage)
            all[i].isCharging = all[i].isCharging && device.isCharging
        }
    }

    /// Low ones first, then by kind.
    public static func sorted(_ devices: [DeviceBattery]) -> [DeviceBattery] {
        devices.sorted { ($0.isLow ? 0 : 1, $0.kind.rawValue, $0.name) < ($1.isLow ? 0 : 1, $1.kind.rawValue, $1.name) }
    }

    /// Your own name isn't news to you: "Sam's Magic Mouse" is just "Mouse". Which AirPods
    /// they are shows in the symbol.
    static func short(_ name: String) -> String? {
        var rest = name[...]
        for mark in ["\u{2019}s ", "'s "] { if let end = rest.range(of: mark)?.upperBound, end < rest.endIndex { rest = rest[end...] } }
        if rest.hasPrefix("Magic ") { rest = rest.dropFirst(6) }
        if rest.hasPrefix("AirPods") { return "AirPods" }
        return rest.allSatisfy(\.isWhitespace) ? nil : String(rest)
    }

    private static func symbol(_ kind: Kind, _ name: String, _ category: String) -> String {
        let isPro = name.contains("airpods pro")
        return switch kind {
        case .phone: "iphone"
        case .tablet: "ipad"
        case .headphones:
            isPro ? "airpodspro" : name.contains("airpods max") ? "airpodsmax" : name.contains("airpods") ? "airpods" : name.contains("beats") ? "beats.headphones"
                : category == "Speaker" ? "hifispeaker.fill" : "headphones"
        case .chargingCase: isPro ? "airpodspro.chargingcase.wireless" : name.contains("airpods") ? "airpods.chargingcase" : "earbuds.case"
        case .mouse: name.contains("magic") ? "magicmouse.fill" : "computermouse.fill"
        case .trackpad: "rectangle.and.hand.point.up.left.fill"
        case .keyboard: "keyboard.fill"
        case .other: name.contains("controller") ? "gamecontroller.fill" : "battery.100percent"
        }
    }
}

/// Notices devices that run low. Once per device, until it has been charged.
public struct DeviceWatch: Sendable {
    private var warned: Set<String> = []
    private var hasSeenAny = false

    public init() {}

    public mutating func update(_ devices: [DeviceBattery], threshold: Int) -> IslandNotice? {
        defer { hasSeenAny = hasSeenAny || !devices.isEmpty }
        for device in devices where device.isCharging || device.percentage > threshold + 5 { warned.remove(device.id) }
        let low = devices.filter { !$0.isCharging && $0.percentage <= threshold && !warned.contains($0.id) }
        warned.formUnion(low.map(\.id))
        // Starting the app isn't news.
        guard hasSeenAny, let lowest = low.min(by: { $0.percentage < $1.percentage }) else { return nil }
        return low.count == 1
            ? IslandNotice(kind: .device, title: "\(lowest.name) Low", detail: lowest.level, symbol: lowest.symbol, tint: .red)
            : IslandNotice(kind: .device, title: "\(low.count) Devices Low", detail: lowest.level, symbol: lowest.symbol, tint: .red)
    }

    /// "AirPods 85%", for something that has just connected.
    public static func connected(_ name: String, symbol: String, battery: DeviceBattery?) -> IslandNotice {
        IslandNotice(kind: .connection, title: DeviceBattery.short(name) ?? "Headphones", detail: battery?.level, symbol: symbol, tint: battery.map { .battery($0.percentage) } ?? .plain)
    }
}

/// Finds the moment when headphones start to be used with this Mac.
///
/// A new sound output is only the simplest sign. macOS keeps AirPods on its list after they
/// went back into their case, so taking them out again changes nothing there. What does
/// change is that they stop charging, or that the sound moves to them.
public struct ConnectionWatch: Sendable {
    public struct Headphones: Sendable, Equatable {
        public var name: String
        public var isCurrent: Bool
        /// `nil` if they don't say. AirPods charge while they are in their case.
        public var isCharging: Bool?
        public init(name: String, isCurrent: Bool, isCharging: Bool? = nil) {
            self.name = name
            self.isCurrent = isCurrent
            self.isCharging = isCharging
        }
    }

    /// Taking them out, putting them in and the sound moving over are one event to you.
    static let quiet: TimeInterval = 20
    private var known: [String: Headphones]?
    private var shown: [String: TimeInterval] = [:]

    public init() {}

    /// Call with every sign of a change. Returns the ones to show, if any.
    public mutating func update(_ list: [Headphones], at now: TimeInterval) -> String? {
        let old = known
        known = Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // What was there when Glance started isn't news.
        guard let old else { return nil }
        // Back in the case or really gone: the next time counts again, however soon it is.
        for name in shown.keys where known?[name] == nil || known?[name]?.isCharging == true { shown[name] = nil }
        for one in list where one.isCharging != true {
            let before = old[one.name]
            let isNew = before == nil, tookOver = one.isCurrent && before?.isCurrent == false, leftTheCase = before?.isCharging == true && one.isCharging == false
            guard isNew || tookOver || leftTheCase else { continue }
            defer { shown[one.name] = now }
            if let last = shown[one.name], now - last < Self.quiet { continue }
            return one.name
        }
        return nil
    }

    /// On their way into the case, AirPods look connected for a moment. So a second look
    /// this much later decides, and if they aren't in use then, it didn't count.
    public static let patience: TimeInterval = 0.8
    public mutating func confirm(_ name: String, in list: [Headphones]) -> Bool {
        if list.contains(where: { $0.name == name && $0.isCharging != true }) { return true }
        shown[name] = nil
        return false
    }
}
