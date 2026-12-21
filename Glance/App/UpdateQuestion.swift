import AppKit
import SwiftUI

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
