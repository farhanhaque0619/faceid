import Foundation
import IOKit.pwr_mgt

/// Keeps the display on and the Mac from locking itself, until you turn it off.
///
/// Locked, only the Mac stays awake and the display may go dark. It never survives a
/// restart of Glance, and gives up when the battery is nearly empty.
final class KeepAwake {
    private(set) var isOn = false
    var onChange: (() -> Void)?
    private var assertion: IOPMAssertionID?
    private var isLocked = false
    static let lowest = 10

    func set(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        renew()
        onChange?()
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        if isOn { renew() }
    }

    func batteryChanged(percentage: Int, isPluggedIn: Bool) { if isOn, !isPluggedIn, percentage <= Self.lowest { set(false) } }

    private func renew() {
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
        guard isOn else { return }
        let type = isLocked ? kIOPMAssertPreventUserIdleSystemSleep : kIOPMAssertPreventUserIdleDisplaySleep
        var id = IOPMAssertionID(0)
        if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Keep Awake is on in Glance" as CFString, &id) == kIOReturnSuccess { assertion = id }
    }
}
