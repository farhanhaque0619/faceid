import Foundation
@testable import GlanceCore
import Testing

@Suite struct DeviceBatteryTests {
    func source(_ category: String, _ name: String, _ level: Int, charging: Bool = false) -> [String: Any] {
        ["Type": "Accessory Source", "Accessory Category": category, "Name": name, "Current Capacity": level, "Max Capacity": 100, "Is Charging": charging, "Is Present": true, "Accessory Identifier": "00:11"]
    }
    func list(_ sources: [[String: Any]]) -> [DeviceBattery] { DeviceBattery.sorted(sources.compactMap(DeviceBattery.init)) }

    @Test func namesWithoutTheOwner() {
        let list = list([
            source("Trackpad", "Sam\u{2019}s Magic Trackpad", 88), source("Audio Battery Case", "Sam\u{2019}s AirPods Pro Case", 77), source("Headset", "Sam\u{2019}s AirPods Pro", 100, charging: true),
        ])
        #expect(list.map(\.name) == ["AirPods", "Case", "Trackpad"])
        #expect(list.map(\.symbol) == ["airpodspro", "airpodspro.chargingcase.wireless", "rectangle.and.hand.point.up.left.fill"])
        #expect(list.map(\.level) == ["100%", "77%", "88%"])
        #expect(list[0].isCharging && !list[1].isCharging)
        #expect(Set(list.map(\.id)).count == 3)
    }

    @Test func oneOfTwoInTheCase() {
        let parts = [source("Headset", "Sam\u{2019}s AirPods Pro", 100), source("Headset", "Sam\u{2019}s AirPods Pro", 64, charging: true), source("Audio Battery Case", "Case", 70)]
        let all = DeviceBattery.joined(parts.compactMap(DeviceBattery.init))
        #expect(all.map(\.name) == ["AirPods", "Case"])
        #expect(all[0].percentage == 64 && !all[0].isCharging)
    }

    @Test func lowOnesComeFirst() {
        let list = list([source("Headset", "AirPods", 90), source("Keyboard", "Magic Keyboard", 12), source("Mouse", "Mouse", 15, charging: true)])
        #expect(list.map(\.kind) == [.keyboard, .headphones, .mouse])
        #expect(list[0].isLow && !list[2].isLow)
    }

    @Test func phonesAreRough() {
        let phone = DeviceBattery(phone: "Sam\u{2019}s iPhone", model: "iPhone17,1", percentage: 50, isRough: true)
        #expect(phone?.level == "~50%" && phone?.name == "iPhone" && phone?.symbol == "iphone")
        let tablet = DeviceBattery(phone: "", model: "iPad16,3", percentage: 20, isRough: true)
        #expect(tablet?.name == "iPad" && tablet?.kind == .tablet && tablet?.isLow == true)
        #expect(DeviceBattery(phone: "x", model: "iPhone1,1", percentage: 0, isRough: true) == nil)
        #expect(DeviceBattery(phone: "x", model: "iPhone1,1", percentage: 101, isRough: false) == nil)
    }

    @Test func exactLevelsReplaceRoughOnes() throws {
        let rough = try [#require(DeviceBattery(phone: "A", model: "iPhone17,1", percentage: 75, isRough: true)), #require(DeviceBattery(phone: "B", model: "iPhone15,2", percentage: 50, isRough: true))]
        let exact = try #require(DeviceBattery(phone: "A", model: "iPhone17,1", percentage: 69, isCharging: true, isRough: false))
        #expect(DeviceBattery.merged(exact: [exact], rough: rough).map(\.level) == ["69%", "~50%"])
        #expect(DeviceBattery.merged(exact: [], rough: rough) == rough)
    }

    @Test func oddEntriesAreLeftOut() {
        #expect(DeviceBattery(["Type": "InternalBattery", "Current Capacity": 90, "Max Capacity": 100]) == nil)
        #expect(DeviceBattery(["Type": "Accessory Source", "Name": "X"]) == nil)
        #expect(DeviceBattery(["Type": "Accessory Source", "Current Capacity": 3, "Max Capacity": 0]) == nil)
        var gone = source("Mouse", "M", 3)
        gone["Is Present"] = false
        #expect(DeviceBattery(gone) == nil)
        #expect(DeviceBattery(source("", "", 40))?.name == "Device")
        #expect(DeviceBattery(source("Mouse", " ", 40))?.name == "Mouse")
    }

    @Test func timeLeft() {
        func text(_ minutes: Int?, plugged: Bool = false, charging: Bool = false) -> String? {
            BatteryWatch.State(percentage: 50, isPluggedIn: plugged, isCharging: charging, minutesLeft: minutes).timeLeft
        }
        #expect(text(312) == "5 hr 12 min left")
        #expect(text(60) == "1 hr left")
        #expect(text(48, plugged: true, charging: true) == "Full in 48 min")
        #expect(text(48, plugged: true) == nil, "plugged in and holding")
        #expect(text(nil) == nil && text(0) == nil)
    }

    @Test func turningToAPage() {
        var a = IslandArbiter()
        a.isEnabled = true
        a.turn(to: .controls)
        #expect(a.openPage == nil, "closed stays closed")
        a.open()
        a.turn(to: .controls)
        #expect(a.openPage == .controls && a.lastPage == .controls)
        a.turn(to: .nowPlaying)
        #expect(a.openPage == .controls, "no page without media")
    }
}
