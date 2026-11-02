import Charts
import SwiftUI

/// RSSI over time. "Live" is this session's packets (last 5 minutes); "Stored"
/// is the saved sightings from the last 24 hours.
struct SignalSection: View {
    enum Range: String, CaseIterable, Identifiable {
        case live = "Live (5 min)"
        case stored = "Stored (24 h)"
        var id: String { rawValue }
    }

    let live: [RSSISample]
    let stored: [RSSIPoint]
    @State private var range = Range.live

    private var points: [RSSIPoint] {
        range == .live ? live.map { RSSIPoint(time: $0.time, rssi: $0.rssi) } : stored
    }

    var body: some View {
        Section {
            Picker("Range", selection: $range) {
                ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if points.isEmpty {
                Text(range == .live ? "Not heard during this session." : "No stored sightings in the last day.")
                    .foregroundStyle(.secondary)
            } else {
                Chart(points) { point in
                    LineMark(x: .value("Time", point.time), y: .value("RSSI", point.rssi))
                        .interpolationMethod(.monotone)
                    if range == .stored {
                        PointMark(x: .value("Time", point.time), y: .value("RSSI", point.rssi)).symbolSize(12)
                    }
                }
                .chartYScale(domain: -105 ... -20)
                .chartYAxisLabel("dBm")
                .frame(height: 180)
            }
        } header: {
            Text("Signal strength")
        } footer: {
            Text("Closer to 0 is stronger. Signal jumps around a lot even when nothing moves, because of reflections and interference.")
        }
    }
}
