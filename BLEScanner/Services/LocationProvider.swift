import CoreLocation
import Foundation
import Observation

/// Where the phone is, so each stored sighting can be stamped with a place.
/// Modest accuracy (about 100 m) to save battery. Everything works without it.
@MainActor @Observable
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var latest: GeoFix?
    private(set) var authorization: CLAuthorizationStatus
    private var wantsUpdates = false

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 25
    }

    func start() {
        wantsUpdates = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        wantsUpdates = false
        manager.stopUpdatingLocation()
    }

    /// The latest fix, if it is fresh enough to describe "now".
    func currentFix() -> GeoFix? {
        guard let latest, Date().timeIntervalSince(latest.timestamp) < 120 else { return nil }
        return latest
    }

    var authorizationLabel: String {
        switch authorization {
        case .authorizedWhenInUse, .authorizedAlways: "Allowed"
        case .denied: "Denied (sightings are saved without a place)"
        case .restricted: "Restricted"
        case .notDetermined: "Not asked yet"
        @unknown default: "Unknown"
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        let fix = GeoFix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                         horizontalAccuracy: location.horizontalAccuracy, timestamp: location.timestamp)
        Task { @MainActor in self.latest = fix }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.wantsUpdates { self.manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Denied or no fix yet: sightings are simply stored without a location.
    }
}
