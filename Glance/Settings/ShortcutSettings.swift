import AppKit
import GlanceCore
import SwiftUI

/// The key combinations, each with a field to type another one.
struct ShortcutSection: View {
    @Bindable var model: AppModel

    var body: some View {
        let shortcuts = model.settings.values.island.shortcuts
        Section {
            Toggle(isOn: $model.preferences.island.shortcuts.isOn) {
                Text("Use keyboard shortcuts")
                Text("They work in every app. Glance only takes combinations that macOS doesn\u{2019}t use and that apps hardly ever do.")
            }
            if shortcuts.isOn { ForEach(ShortcutAction.allCases, id: \.self) { ShortcutRow(model: model, action: $0) } }
        } header: { Text("Keyboard shortcuts") } footer: {
            if shortcuts.isOn, NSWorkspace.shared.isVoiceOverEnabled { Text("VoiceOver uses combinations with Control and Option itself, so those are off while it runs.") }
        }
    }
}

private struct ShortcutRow: View {
    let model: AppModel
    let action: ShortcutAction
    @State private var isTyping = false
    @State private var problem: String?

    var body: some View {
        let shortcuts = model.settings.values.island.shortcuts, current = shortcuts[action]
        LabeledContent {
            HStack(spacing: 6) {
                Button { begin() } label: {
                    Text(isTyping ? "Type it now\u{2026}" : current.map(Hotkeys.name) ?? "None").monospacedDigit().frame(minWidth: 86)
                }
                .background { if isTyping { KeyCatcher(onKeys: typed, onEnd: end) } }
                .accessibilityLabel("\(action.title): \(current.map(Hotkeys.name) ?? "none")")
                if isTyping { Button("Cancel") { end() } } else if current != nil {
                    Button { change(nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Remove")
                } else {
                    Button("Reset") { change(Shortcuts.standard[action]) }
                }
            }
        } label: {
            Text(action.title)
            if let problem = problem ?? current.flatMap(standing) { Text(problem).foregroundStyle(.orange) }
        }
    }

    private func others() -> [KeyShortcut] { ShortcutAction.allCases.filter { $0 != action }.compactMap { model.settings.values.island.shortcuts[$0] } }

    /// macOS may have got the same one later, in System Settings.
    private func standing(_ key: KeyShortcut) -> String? { key.problem(system: Hotkeys.system(), others: others())?.message }

    private func begin() {
        problem = nil
        isTyping = true
        // Otherwise the old one would fire instead of being seen here.
        model.island.hotkeys.isPaused = true
    }

    private func end() {
        isTyping = false
        model.island.hotkeys.isPaused = false
    }

    private func typed(_ key: KeyShortcut) {
        if let wrong = key.problem(system: Hotkeys.system(), others: others()) { return problem = wrong.message }
        change(key)
        end()
    }

    private func change(_ key: KeyShortcut?) {
        problem = nil
        model.settings.values.island.shortcuts[action] = key
    }
}

/// Takes the keyboard while a combination is being typed. Escape gives up.
private struct KeyCatcher: NSViewRepresentable {
    let onKeys: (KeyShortcut) -> Void
    let onEnd: () -> Void

    final class Catcher: NSView {
        var onKeys: ((KeyShortcut) -> Void)?, onEnd: (() -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                window?.makeFirstResponder(self)
            }
        }
        /// Before the menus see it, or Command-Q would quit instead of being refused.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            take(event)
            return true
        }
        override func keyDown(with event: NSEvent) { take(event) }
        private func take(_ event: NSEvent) {
            if event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) { onEnd?() ; return }
            onKeys?(KeyShortcut(keyCode: event.keyCode, modifiers: Hotkeys.modifiers(of: event.modifierFlags)))
        }
        override func resignFirstResponder() -> Bool {
            DispatchQueue.main.async { [weak self] in self?.onEnd?() }
            return true
        }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { (view.onKeys, view.onEnd) = (onKeys, onEnd) }
}
