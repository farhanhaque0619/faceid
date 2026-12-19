import AppKit
import GlanceCore

/// The menu bar icon and its menu.
final class StatusItem: NSObject, NSMenuDelegate {
    var onOpenSettings: ((SettingsSection?) -> Void)?
    var onOpenSetup: (() -> Void)?
    var onEnterPassword: (() -> Void)?

    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    init(model: AppModel) {
        self.model = model
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refresh()
    }

    func refresh() {
        let readiness = model.coordinator.readiness
        item.button?.image = MenuBarIcon.image(for: readiness)
        item.button?.setAccessibilityLabel("Glance. \(readiness.message)")
        item.button?.toolTip = "Glance: \(readiness.message)"
    }

    /// Built when opened, so it's always current and costs nothing in between.
    func menuNeedsUpdate(_ menu: NSMenu) {
        model.permissions.refresh()
        model.session.validate()
        refresh()
        menu.removeAllItems()
        let readiness = model.coordinator.readiness
        let status = add(readiness.message, enabled: false)
        status.image = MenuBarIcon.image(for: readiness)

        switch readiness {
        case .notSetUp: add("Set Up Glance…") { $0.onOpenSetup?() }
        case .permissionMissing: add("Fix Permissions…") { $0.onOpenSettings?(.general) }
        case .passwordNeedsReentry, .noPassword: add("Enter Your Password…") { $0.onEnterPassword?() }
        case .noFaces: add("Add a Face…") { $0.onOpenSettings?(.identities) }
        case .dataUnreadable: add("Show Details…") { $0.onOpenSettings?(.security) }
        case .turnedOff: add("Turn On Face Unlock") { $0.model.settings.values.enabled = true }
        default: break
        }

        if readiness != .notSetUp {
            menu.addItem(.separator())
            if model.settings.values.pause.isPaused(at: Date()) {
                add("Resume Face Unlock") { $0.model.pause(.active) }
            } else if readiness != .turnedOff {
                let pause = add("Pause Face Unlock")
                let choices = NSMenu()
                choices.autoenablesItems = false
                add("For 1 Hour", to: choices) { $0.model.pause(.pausedUntil(Date().addingTimeInterval(3600))) }
                add("Until Tomorrow Morning", to: choices) { $0.model.pause(.pausedUntil(Self.tomorrowMorning())) }
                add("Until the Next Unlock", to: choices) { $0.model.pause(.pausedUntilNextUnlock) }
                add("Until I Resume It", to: choices) { $0.model.pause(.pausedIndefinitely) }
                pause.submenu = choices
            }
            if model.session.isAuthorized {
                add("Lock Session Now") { $0.model.session.lock() }
            } else {
                add("Authorize with Touch ID…") { $0.model.authorize() }
            }
            add("Test Scan", enabled: model.session.isAuthorized && !model.coordinator.isTesting) { $0.model.coordinator.testScan() }
        }
        menu.addItem(.separator())
        add("Settings…", key: ",") { $0.onOpenSettings?(nil) }
        if case .available(let update) = model.updates.state {
            add("Update to Glance \(update.version)…") { $0.onOpenSettings?(.about) }
        } else if model.updates.isAvailable {
            add("Check for Updates…", enabled: !model.updates.isBusy) {
                $0.onOpenSettings?(.about)
                let updates = $0.model.updates
                Task { await updates.check() }
            }
        }
        menu.addItem(.separator())
        add("Quit Glance", key: "q") { _ in NSApp.terminate(nil) }
    }

    private static func tomorrowMorning() -> Date {
        let calendar = Calendar.current
        return calendar.nextDate(after: Date(), matching: DateComponents(hour: 8), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(43_200)
    }

    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    @discardableResult
    private func add(
        _ title: String, to target: NSMenu? = nil, key: String = "", enabled: Bool = true, _ action: ((StatusItem) -> Void)? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: key)
        item.isEnabled = enabled
        if let action {
            let holder = Action { [weak self] in if let self { action(self) } }
            item.target = holder
            item.action = #selector(Action.fire)
            // Menu items hold their target weakly.
            item.representedObject = holder
        }
        (target ?? menu).addItem(item)
        return item
    }
}

/// The notch's little face as a template image; its expression is the state.
enum MenuBarIcon {
    static func image(for readiness: Readiness) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            draw(readiness)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = readiness.message
        return image
    }

    private static func draw(_ readiness: Readiness) {
        NSColor.black.set()
        let ring = NSBezierPath(ovalIn: CGRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5))
        ring.lineWidth = 1.5
        let isOff = [.turnedOff, .notSetUp].contains(readiness)
        if isOff { ring.setLineDash([2.4, 2.2], count: 2, phase: 0) }
        ring.stroke()

        func line(_ points: [CGPoint], width: CGFloat = 1.6) {
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.move(to: points[0])
            for point in points.dropFirst() { path.line(to: point) }
            path.stroke()
        }
        func mouth(_ bend: CGFloat) {
            let path = NSBezierPath()
            path.lineWidth = 1.4
            path.lineCapStyle = .round
            path.move(to: CGPoint(x: 6.4, y: 11.2))
            path.curve(to: CGPoint(x: 11.6, y: 11.2), controlPoint1: CGPoint(x: 7.6, y: 11.2 + bend), controlPoint2: CGPoint(x: 10.4, y: 11.2 + bend))
            path.stroke()
        }
        switch readiness {
        case .paused:
            line([CGPoint(x: 7, y: 6.4), CGPoint(x: 7, y: 11.6)], width: 1.9)
            line([CGPoint(x: 11, y: 6.4), CGPoint(x: 11, y: 11.6)], width: 1.9)
        case .permissionMissing, .dataUnreadable, .noPassword, .noFaces, .passwordNeedsReentry:
            line([CGPoint(x: 9, y: 5), CGPoint(x: 9, y: 9.6)], width: 1.9)
            line([CGPoint(x: 9, y: 12.6), CGPoint(x: 9, y: 12.7)], width: 2)
        case .sessionLocked, .coolingDown:
            // Asleep.
            line([CGPoint(x: 5.4, y: 8), CGPoint(x: 7.6, y: 8)])
            line([CGPoint(x: 10.4, y: 8), CGPoint(x: 12.6, y: 8)])
            mouth(1)
        case .ready, .turnedOff, .notSetUp:
            line([CGPoint(x: 6.6, y: 6.4), CGPoint(x: 6.6, y: 8.2)], width: 1.9)
            line([CGPoint(x: 11.4, y: 6.4), CGPoint(x: 11.4, y: 8.2)], width: 1.9)
            mouth(isOff ? 0 : 2)
        }
    }
}
