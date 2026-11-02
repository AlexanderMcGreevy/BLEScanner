import BLECore
import SwiftUI

/// Screen 1: everything in range right now, with live signal strength.
struct NearbyView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case signal = "Signal strength"
        case lastSeen = "Last seen"
        case name = "Name"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var app
    @State private var sort = Sort.signal
    @State private var search = ""
    @State private var starredOnly = false

    /// Devices heard in the last 5 minutes; ones quiet for 30 s are dimmed.
    private var rows: [LiveDevice] {
        let cutoff = Date().addingTimeInterval(-300)
        var devices = app.live.devices.values.filter { $0.lastSeen >= cutoff }
        if starredOnly { devices = devices.filter { $0.badge?.isStarred ?? false } }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            devices = devices.filter { device in
                [device.displayName, device.name ?? "", device.id.uuidString, Labels.company(device.advertisement.companyID) ?? "",
                 device.category.rawValue]
                    .contains { $0.lowercased().contains(query) }
            }
        }
        switch sort {
        case .signal: return devices.sorted { ($0.rssi, $0.id.uuidString) > ($1.rssi, $1.id.uuidString) }
        case .lastSeen: return devices.sorted { $0.lastSeen > $1.lastSeen }
        case .name: return devices.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }
    }

    var body: some View {
        NavigationStack {
            let rows = rows
            List {
                if let message = app.scannerState.message {
                    Section { StatusBanner(message: message) }
                }
                if app.usesFakeScanner {
                    Section {
                        StatusBanner(message: "Showing pretend devices: the Simulator has no Bluetooth.", systemImage: "theatermasks")
                    }
                }
                if !app.isScanning {
                    Section { StatusBanner(message: "Scanning is paused.", systemImage: "pause.circle") }
                }
                Section {
                    ForEach(rows) { device in
                        NavigationLink(value: DeviceRoute.peripheral(device.id)) {
                            DeviceRow(device: device)
                        }
                    }
                } header: {
                    Text(rows.count == 1 ? "1 device" : "\(rows.count) devices")
                }
            }
            .overlay {
                if rows.isEmpty, app.scannerState == .ready, app.isScanning, search.isEmpty {
                    ContentUnavailableView("Listening…", systemImage: "antenna.radiowaves.left.and.right",
                                           description: Text("Devices appear here as soon as they advertise."))
                }
            }
            .searchable(text: $search, prompt: "Name, company, category or ID")
            .navigationTitle("Nearby")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await app.toggleScanning() }
                    } label: {
                        Label(app.isScanning ? "Pause" : "Scan", systemImage: app.isScanning ? "pause.fill" : "play.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort by", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Starred only", isOn: $starredOnly)
                    } label: {
                        Label("Sort and filter", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .navigationDestination(for: DeviceRoute.self) { DeviceDetailView(route: $0) }
        }
    }
}

struct DeviceRow: View {
    let device: LiveDevice

    var body: some View {
        let quiet = Date().timeIntervalSince(device.lastSeen) > 30
        HStack(spacing: 10) {
            CategoryIcon(category: device.category)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.displayName).font(.headline).lineLimit(1)
                    if device.badge?.isStarred ?? false {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
                    } else if device.isNew {
                        Tag("NEW", color: .green)
                    }
                }
                Text([device.id.short, Labels.company(device.advertisement.companyID)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(device.category.rawValue + (device.badge?.categoryIsGuess ?? true ? " (guess)" : ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                SignalBars(rssi: device.rssi)
                Text("\(device.rssi) dBm").font(.caption.monospacedDigit())
                Text(device.lastSeen, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .opacity(quiet ? 0.5 : 1)
    }
}
