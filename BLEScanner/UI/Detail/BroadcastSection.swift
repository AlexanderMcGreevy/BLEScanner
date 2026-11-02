import BLECore
import SwiftUI

/// Everything the device broadcasts without connecting. Raw hex always sits
/// beside the decoded names, so nothing is hidden behind a label.
struct BroadcastSection: View {
    let advertisement: AdvertisementSnapshot?
    let peripheralName: String?
    let rssi: Int?
    let isLive: Bool

    var body: some View {
        Section {
            if let advertisement {
                LabeledContent("Advertised name", value: advertisement.localName ?? "none")
                if let peripheralName, peripheralName != advertisement.localName {
                    LabeledContent("Name cached by iOS", value: peripheralName)
                }
                if let rssi { LabeledContent("Signal (RSSI)", value: "\(rssi) dBm") }
                LabeledContent("TX power", value: advertisement.txPowerLevel.map { "\($0) dBm" } ?? "not sent")
                LabeledContent("Connectable", value: advertisement.isConnectable.map { $0 ? "Yes" : "No" } ?? "unknown")
                if let data = advertisement.manufacturerData {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Manufacturer data").font(.subheadline)
                        Text(Labels.company(advertisement.companyID) ?? "Too short for a company ID")
                            .font(.caption).foregroundStyle(.secondary)
                        HexText(data: data)
                    }
                }
                ForEach(advertisement.serviceData.keys.sorted(), id: \.self) { uuid in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Service data").font(.subheadline)
                        Text("\(Labels.service(uuid)) (\(uuid))").font(.caption).foregroundStyle(.secondary)
                        HexText(data: advertisement.serviceData[uuid]!)
                    }
                }
                UUIDList(title: "Services offered", uuids: advertisement.serviceUUIDs)
                UUIDList(title: "Overflow services", uuids: advertisement.overflowServiceUUIDs)
                UUIDList(title: "Services looked for (solicited)", uuids: advertisement.solicitedServiceUUIDs)
            } else {
                Text("No broadcast recorded yet.").foregroundStyle(.secondary)
            }
        } header: {
            Text(isLive ? "Broadcast (live)" : "Broadcast (last stored)")
        } footer: {
            Text("This is what the device announces to anyone nearby, several times a second. iOS hands apps these fields already parsed; the raw packet and the real hardware address stay hidden.")
        }
    }
}

private struct UUIDList: View {
    let title: String
    let uuids: [String]

    var body: some View {
        if !uuids.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline)
                ForEach(uuids, id: \.self) { uuid in
                    HStack {
                        Text(Labels.service(uuid))
                        Spacer()
                        Text(uuid).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

/// The changing-byte highlighter: which bytes of each field change between broadcasts.
struct ByteChangesSection: View {
    let trackers: [(field: String, tracker: ByteChangeTracker)]

    var body: some View {
        Section {
            if trackers.isEmpty {
                Text("No manufacturer or service data to compare.").foregroundStyle(.secondary)
            }
            ForEach(trackers, id: \.field) { entry in
                ByteGrid(field: entry.field, analysis: entry.tracker.analysis)
            }
        } header: {
            Text("Changing bytes")
        } footer: {
            Text("Each box is one byte of the newest broadcast, numbered from 0. Orange bytes changed between broadcasts (darker = more often). A sensor's reading usually lives in the few bytes that change.")
        }
    }
}

struct ByteGrid: View {
    let field: String
    let analysis: ByteChangeAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(field).font(.subheadline)
                Spacer()
                Text(analysis.payloadCount == 1 ? "1 version seen" : "\(analysis.payloadCount) versions compared")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 4), count: 8), alignment: .leading, spacing: 4) {
                ForEach(analysis.positions) { position in
                    VStack(spacing: 0) {
                        Text(position.latest.map { String(format: "%02X", $0) } ?? "--")
                            .font(.system(.callout, design: .monospaced).weight(position.isChanging ? .bold : .regular))
                        Text("\(position.index)").font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    .frame(width: 34, height: 34)
                    .background(color(position), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Byte \(position.index), \(position.isChanging ? "changing" : "fixed")")
                }
            }
            let changing = analysis.positions.filter(\.isChanging)
            if analysis.payloadCount > 1 {
                if changing.isEmpty {
                    Text("Nothing changed.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(changing) { position in
                        Text("Byte \(position.index): changed \(position.changeCount) of \(position.comparisons) times, \(position.distinctValues) different values\(position.presentInAll ? "" : ", missing in shorter versions")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if analysis.lengthVaries { Text("The length changes between versions.").font(.caption).foregroundStyle(.orange) }
        }
        .padding(.vertical, 2)
    }

    private func color(_ position: ByteChangeAnalysis.Position) -> Color {
        guard position.isChanging else { return Color.secondary.opacity(0.08) }
        return Color.orange.opacity(0.25 + 0.6 * max(position.changeRate, position.presentInAll ? 0 : 0.5))
    }
}
