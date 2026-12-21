import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        // NSApplication keeps only a weak reference.
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var statusItem: StatusItem?
    private let navigation = SettingsNavigation()
    private lazy var setupWindow = HostedWindow(title: "Set Up Glance")
    private lazy var settingsWindow = HostedWindow(title: "Glance Settings", isResizable: true)
    private lazy var labWindow = HostedWindow(title: "Face Lab")
    private lazy var passwordWindow = HostedWindow(title: "Glance")
    private lazy var updateWindow = HostedWindow(title: "Glance")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy would also react to the lock screen and could type twice.
        // macOS can still list a copy that has just quit, as after an update, so ask about the process too.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .map(\.processIdentifier).filter { $0 != getpid() && $0 > 0 && kill($0, 0) == 0 }
        guard others.isEmpty else { return NSApp.terminate(nil) }
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.mainMenu(settings: #selector(openSettings), target: self)
        let model = AppModel(), statusItem = StatusItem(model: model)
        self.model = model
        self.statusItem = statusItem
        model.onStatusChange = { [weak statusItem] in statusItem?.refresh() }
        model.onNeedsPassword = { [weak self] in self?.showPassword() }
        model.onAskAboutUpdates = { [weak self] in self?.askAboutUpdates() }
        statusItem.onOpenSettings = { [weak self] in self?.showSettings($0) }
        model.notch.onOpenSettings = { [weak self] in self?.showSettings(.island) }
        statusItem.onOpenSetup = { [weak self] in self?.showSetup() }
        statusItem.onEnterPassword = { [weak self] in self?.showPassword() }
        model.start()
        statusItem.refresh()
        if !model.settings.values.onboardingComplete { showSetup() }
    }

    /// Opening the app again (from Finder or Spotlight) is how to reach it if the menu bar is full.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if model?.settings.values.onboardingComplete == true { showSettings(nil) } else { showSetup() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.island.shutDown()
        model?.coordinator.scanner.cancel()
        model?.session.lock()
    }

    @objc private func openSettings() { showSettings(nil) }

    private func showSetup() {
        guard let model else { return }
        setupWindow.show { OnboardingView(model: model, onFinish: { [weak self] in self?.setupWindow.close() }) }
    }

    private func showSettings(_ section: SettingsSection?) {
        guard let model else { return }
        guard model.settings.values.onboardingComplete else { return showSetup() }
        if let section { navigation.section = section }
        settingsWindow.show {
            SettingsView(model: model, navigation: navigation, openFaceLab: { [weak self] in self?.showLab() }, onErased: { [weak self] in
                self?.settingsWindow.close()
                self?.showSetup()
            })
        }
    }

    private func showLab() {
        guard let model else { return }
        labWindow.show { FaceLabView(lab: FaceLabController(model: model)) }
    }

    private func showPassword() {
        guard let model else { return }
        passwordWindow.show {
            PasswordPrompt(model: model, onDone: { [weak self] in self?.passwordWindow.close() })
        }
    }

    private func askAboutUpdates() {
        guard let model else { return }
        updateWindow.show { UpdateQuestion(model: model, onDone: { [weak self] in self?.updateWindow.close() }) }
    }

    /// A menu bar app shows no main menu, but Copy, Paste and Close still work through it.
    private static func mainMenu(settings: Selector, target: AnyObject) -> NSMenu {
        func submenu(_ title: String, _ items: [(String, Selector, String, AnyObject?)]) -> NSMenuItem {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            for (name, action, key, target) in items {
                let item = NSMenuItem(title: name, action: action, keyEquivalent: key)
                item.target = target
                menu.addItem(item)
            }
            holder.submenu = menu
            return holder
        }
        let main = NSMenu()
        main.addItem(submenu("Glance", [
            ("Settings…", settings, ",", target), ("Hide Glance", #selector(NSApplication.hide(_:)), "h", nil),
            ("Quit Glance", #selector(NSApplication.terminate(_:)), "q", nil),
        ]))
        main.addItem(submenu("Edit", [
            ("Undo", Selector(("undo:")), "z", nil), ("Redo", Selector(("redo:")), "Z", nil), ("Cut", #selector(NSText.cut(_:)), "x", nil),
            ("Copy", #selector(NSText.copy(_:)), "c", nil), ("Paste", #selector(NSText.paste(_:)), "v", nil),
            ("Select All", #selector(NSText.selectAll(_:)), "a", nil),
        ]))
        main.addItem(submenu("Window", [
            ("Close", #selector(NSWindow.performClose(_:)), "w", nil), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", nil),
        ]))
        return main
    }
}

/// Asks for the password again after a typed one failed.
private struct PasswordPrompt: View {
    let model: AppModel, onDone: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Heading(
                "Enter your Mac password",
                model.settings.values.passwordNeedsReentry
                    ? "The stored password didn't unlock your Mac. If you changed it recently, enter the new one. Until then, face unlock is off and Glance won't type anything."
                    : "Glance needs it to unlock your Mac. It is encrypted and stored on this Mac only."
            )
            if model.session.isAuthorized {
                PasswordEntry(model: model, onStored: onDone)
            } else {
                LockedNotice(model: model, text: "Authorize first, so the password can be encrypted.")
            }
            Button("Not Now", action: onDone).keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .frame(width: 440)
    }
}

/// Asked once, after the first update that was installed by hand.
struct UpdateQuestion: View {
    let model: AppModel, onDone: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            Heading("Glance is now \(model.updates.version)", "Should it stay up to date by itself? Glance then asks GitHub once a day for a new version, checks its signature and installs it when that doesn\u{2019}t interrupt you. Nothing about you or this Mac is sent.")
            HStack {
                Button("Not Now") { answer(false) }.keyboardShortcut(.cancelAction)
                Button("Update Automatically") { answer(true) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            Text("You can change this in Settings under About.").font(.callout).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(width: 460)
    }

    private func answer(_ yes: Bool) {
        // Closed first: an open window would hold an update back.
        onDone()
        model.settings.values.wasAskedAboutUpdates = true
        if yes { model.settings.values.updatesAutomatically = true }
    }
}

/// A window whose SwiftUI content exists only while it's open, so a closed
/// window holds no camera, no timers and no memory.
final class HostedWindow: NSObject, NSWindowDelegate {
    private let title: String, isResizable: Bool
    private var window: NSWindow?

    init(title: String, isResizable: Bool = false) {
        self.title = title
        self.isResizable = isResizable
    }

    func show(@ViewBuilder _ content: () -> some View) {
        if window == nil {
            let host = NSHostingController(rootView: content())
            let window = NSWindow(contentViewController: host)
            window.title = title
            window.styleMask = isResizable ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            if isResizable { window.setContentSize(NSSize(width: 760, height: 580)) }
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}
