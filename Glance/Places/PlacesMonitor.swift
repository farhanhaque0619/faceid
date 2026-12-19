import CoreLocation
import CoreWLAN
import GlanceCore
import os

/// Answers "is this a trusted place?" from the current Wi-Fi name and location.
/// Does nothing at all, and asks for nothing, while the feature is off.
@Observable
final class PlacesMonitor: NSObject {
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var verdict: PlaceVerdict = .notRequired
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var isMonitoringWiFi = false
    @ObservationIgnored private var fix: (location: CLLocation, at: TimeInterval)?
    @ObservationIgnored private var pendingFixes: [CheckedContinuation<CLLocation?, Never>] = []

    init(settings: SettingsStore) {
        self.settings = settings
        super.init()
        configure()
    }

    var hasPermission: Bool { authorization == .authorizedAlways || authorization == .authorized }
    /// macOS only reveals the network's name to apps with Location permission.
    var currentNetwork: String? { hasPermission ? CWWiFiClient.shared().interface()?.ssid() : nil }

    /// Call when the setting or the list of places changes.
    func configure() {
        guard settings.values.placesEnabled else {
            manager = nil
            stopMonitoringWiFi()
            fix = nil
            return publish()
        }
        if manager == nil {
            let manager = CLLocationManager()
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.delegate = self
            self.manager = manager
            authorization = manager.authorizationStatus
        }
        startMonitoringWiFi()
        refresh()
    }

    /// Only from an explicit user action in Settings.
    func requestPermission() { manager?.requestWhenInUseAuthorization() }

    /// Reads the network now and asks for a fresh location if any place needs one.
    func refresh() {
        publish()
        if hasPermission, settings.values.places.contains(where: { $0.area != nil }), !verdict.allowsUnlock { manager?.requestLocation() }
    }

    /// Anything remembered from before sleep may be about somewhere else.
    func forgetReadings() {
        fix = nil
        publish()
    }

    func currentLocation() async -> CLLocation? {
        guard hasPermission, let manager else { return nil }
        return await withCheckedContinuation { continuation in
            pendingFixes.append(continuation)
            manager.requestLocation()
        }
    }

    private func publish() {
        let next = PlaceRules.evaluate(
            enabled: settings.values.placesEnabled, hasPermission: hasPermission, places: settings.values.places,
            reading: PlaceReading(
                ssid: currentNetwork, latitude: fix?.location.coordinate.latitude ?? 0, longitude: fix?.location.coordinate.longitude ?? 0,
                accuracy: fix?.location.horizontalAccuracy, age: fix.map { MonotonicClock.now() - $0.at } ?? 0
            )
        )
        guard next != verdict else { return }
        verdict = next
        onChange?()
    }

    /// Re-evaluated at the moment of use, so a stale answer can't open the gate.
    func currentVerdict() -> PlaceVerdict {
        publish()
        return verdict
    }

    private func startMonitoringWiFi() {
        guard !isMonitoringWiFi else { return }
        CWWiFiClient.shared().delegate = self
        isMonitoringWiFi = (try? CWWiFiClient.shared().startMonitoringEvent(with: .ssidDidChange)) != nil
    }

    private func stopMonitoringWiFi() {
        guard isMonitoringWiFi else { return }
        try? CWWiFiClient.shared().stopMonitoringAllEvents()
        isMonitoringWiFi = false
    }

    private func received(_ location: CLLocation?) {
        if let location {
            // Core Location may first hand back an old cached fix; keep its real age.
            let age = max(0, -location.timestamp.timeIntervalSinceNow)
            fix = (location, MonotonicClock.now() - age)
        }
        for continuation in pendingFixes { continuation.resume(returning: location) }
        pendingFixes.removeAll()
        publish()
    }
}

extension PlacesMonitor: CLLocationManagerDelegate, CWEventDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.authorization = status
                self.refresh()
                self.onChange?()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let latest = locations.last
        DispatchQueue.main.async { MainActor.assumeIsolated { self.received(latest) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.received(nil) } }
    }

    nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
    }
}
