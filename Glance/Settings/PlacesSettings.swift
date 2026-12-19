import CoreLocation
import GlanceCore
import SwiftUI

struct PlacesSettings: View {
    @Bindable var model: AppModel
    @State private var editing: TrustedPlace?

    var body: some View {
        Section {
            Toggle(isOn: $model.preferences.placesEnabled) {
                Text("Unlock only at trusted places")
                Text("Everywhere else, face unlock stays off and the camera doesn't turn on.")
            }
        } footer: {
            Text("macOS treats Wi-Fi names as location information, so this needs Location permission. Glance uses it only here, and only on this Mac. Anyone can give a network the same name as yours, so treat this as an extra limit, not as proof.")
        }
        if model.settings.values.placesEnabled {
            if !model.places.hasPermission {
                Section {
                    LabeledContent("Location access is needed. Until then, face unlock stays off.") {
                        Button(model.places.authorization == .notDetermined ? "Allow…" : "Open Settings…") {
                            if model.places.authorization == .notDetermined { model.places.requestPermission() } else { Permissions.open(.location) }
                        }
                    }
                }
            } else {
                Section { Label(status, systemImage: model.places.verdict.allowsUnlock ? "checkmark.circle.fill" : "xmark.circle.fill") }
            }
            Section("Places") {
                if model.settings.values.places.isEmpty { Text("Add a place to use face unlock there.").foregroundStyle(.secondary) }
                ForEach(model.settings.values.places) { place in
                    LabeledContent {
                        Button("Edit…") { editing = place }
                        Button("Remove", role: .destructive) { model.settings.values.places.removeAll { $0.id == place.id } }
                    } label: {
                        Text(place.name)
                        Text(summary(place))
                    }
                }
                Button("Add a Place…") { editing = TrustedPlace(name: "") }.disabled(!model.places.hasPermission)
            }
            .sheet(item: $editing) { place in
                PlaceSheet(place: place, places: model.places) { saved in
                    if let index = model.settings.values.places.firstIndex(where: { $0.id == saved.id }) {
                        model.settings.values.places[index] = saved
                    } else { model.settings.values.places.append(saved) }
                }
            }
        }
    }

    private var status: String {
        switch model.places.verdict {
        case .trusted(let name): "You're at \u{201C}\(name)\u{201D}"
        case .untrusted: "This isn't a trusted place"
        case .unknown: "Can't tell where you are yet"
        case .noPermission: "Location access is off"
        case .notRequired: "Off"
        }
    }

    private func summary(_ place: TrustedPlace) -> String {
        var parts = place.networks.isEmpty ? [] : ["Wi-Fi: " + place.networks.joined(separator: ", ")]
        if let area = place.area { parts.append("Within \(Int(area.radius)) m of a saved location") }
        return parts.isEmpty ? "Nothing set, so it never matches" : parts.joined(separator: " · ")
    }
}

private struct PlaceSheet: View {
    @State var place: TrustedPlace
    let places: PlacesMonitor
    let onSave: (TrustedPlace) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var network = ""
    @State private var isLocating = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $place.name, prompt: Text("Home"))
                Section("Wi-Fi networks") {
                    ForEach(place.networks, id: \.self) { name in
                        LabeledContent(name) { Button("Remove") { place.networks.removeAll { $0 == name } } }
                    }
                    HStack {
                        TextField("Network name", text: $network).labelsHidden().onSubmit { add(network) }
                        Button("Add") { add(network) }.disabled(network.isEmpty)
                    }
                    if let current = places.currentNetwork, !place.networks.contains(current) { Button("Add \u{201C}\(current)\u{201D}, the current network") { add(current) } }
                }
                Section("Location") {
                    if let area = place.area {
                        Slider(value: Binding(get: { area.radius }, set: { place.area?.radius = $0 }), in: 100...1000, step: 50) {
                            Text("Radius")
                            Text("\(Int(area.radius)) m")
                        }
                        Button("Remove Location") { place.area = nil }
                    } else {
                        Button(isLocating ? "Finding your location…" : "Use My Current Location", action: locate).disabled(isLocating)
                    }
                    if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    place.name = place.name.trimmingCharacters(in: .whitespaces)
                    onSave(place)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(place.name.trimmingCharacters(in: .whitespaces).isEmpty || (place.area == nil && place.networks.isEmpty))
            }
            .padding(16)
        }
        .frame(width: 440, height: 470)
    }

    private func add(_ name: String) {
        guard !name.isEmpty, !place.networks.contains(name) else { return }
        place.networks.append(name)
        network = ""
    }

    private func locate() {
        isLocating = true
        problem = nil
        Task {
            if let location = await places.currentLocation() {
                place.area = .init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, radius: max(150, location.horizontalAccuracy.rounded(.up)))
            } else { problem = "macOS couldn't find your location." }
            isLocating = false
        }
    }
}
