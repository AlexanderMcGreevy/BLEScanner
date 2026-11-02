import MapKit
import SwiftUI

/// First/last seen, how often, and where.
struct HistorySection: View {
    let summary: ProfileSummary
    let history: ProfileHistory?

    var body: some View {
        Section {
            LabeledContent("First seen", value: summary.firstSeen.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("Last seen", value: summary.lastSeen.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("Times seen (stored)", value: "\(summary.sightingCount)")
            if let history {
                LabeledContent("Stored in last 7 days", value: "\(history.storedSightings)")
                if let strongest = history.strongest {
                    SightingMap(strongest: strongest, others: history.located)
                        .frame(height: 220)
                        .listRowInsets(EdgeInsets())
                    Text("Pin: where the signal was strongest (\(strongest.rssi) dBm, \(strongest.time.formatted(date: .abbreviated, time: .shortened))). Dots: other stored sightings.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No sightings with a location yet. Location is added when you allow it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("History and place")
        } footer: {
            Text("A sighting's place is the phone's location at that moment. BLE only reaches a few tens of metres, so the device was nearby.")
        }
    }
}

struct SightingMap: View {
    let strongest: LocatedSighting
    let others: [LocatedSighting]

    var body: some View {
        let center = CLLocationCoordinate2D(latitude: strongest.latitude, longitude: strongest.longitude)
        Map(initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: 400, longitudinalMeters: 400))) {
            ForEach(others) { sighting in
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: sighting.latitude, longitude: sighting.longitude)) {
                    Circle().fill(.blue.opacity(0.35)).frame(width: 8, height: 8)
                }
            }
            Marker("Strongest", systemImage: "dot.radiowaves.left.and.right", coordinate: center)
        }
    }
}
