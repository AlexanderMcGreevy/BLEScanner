import BLECore
import SwiftUI

/// Screen 1: everything in range right now, closest first.
struct NearbyView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case closest = "Closest first"
        case lastSeen = "Last seen"
        case name = "Name"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var app
    @AppStorage("nearby.sort") private var sort = Sort.closest
    @AppStorage("nearby.groupLookalikes") private var groupLookalikes = true
    @AppStorage("nearby.showDeparted") private var showDeparted = false
    @State private var search = ""
    @State private var starredOnly = false
    @State private var finding: FindTarget?
    @State private var showingHelp = false

    /// Hidden after this long without a packet (devices that changed address go quiet at once).
    private var window: TimeInterval { showDeparted ? 300 : 60 }
    /// Look-alikes are grouped once there are at least this many.
    static let groupThreshold = 3

    private var devices: [LiveDevice] {
        let cutoff = Date().addingTimeInterval(-window)
        var devices = app.live.devices.values.filter { $0.lastSeen >= cutoff }
        if starredOnly { devices = devices.filter { $0.badge?.isStarred ?? false } }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            devices = devices.filter { device in
                [device.displayName, device.name ?? "", device.id.uuidString, device.peripheralID.uuidString,
                 Labels.company(device.advertisement.companyID) ?? "", device.category.rawValue, device.kind]
                    .contains { $0.lowercased().contains(query) }
            }
        }
        return sorted(devices)
    }

    private func sorted(_ devices: [LiveDevice]) -> [LiveDevice] {
        switch sort {
        case .closest: devices.sorted { ($0.estimatedMetres, $0.id.uuidString) < ($1.estimatedMetres, $1.id.uuidString) }
        case .lastSeen: devices.sorted { $0.lastSeen > $1.lastSeen }
        case .name: devices.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }
    }

    /// Rows in display order: single devices, and groups of nameless look-alikes
    /// placed where their first (closest, newest…) member would be.
    private func entries(_ devices: [LiveDevice]) -> [Entry] {
        guard groupLookalikes, search.isEmpty else { return devices.map(Entry.device) }
        let groups = Dictionary(grouping: devices.filter(\.isAnonymous), by: \.kind)
            .filter { $0.value.count >= Self.groupThreshold }
        var placed: Set<String> = []
        var result: [Entry] = []
        for device in devices {
            if device.isAnonymous, let members = groups[device.kind] {
                if placed.insert(device.kind).inserted { result.append(.group(device.kind, members)) }
            } else {
                result.append(.device(device))
            }
        }
        return result
    }

    enum Entry: Identifiable {
        case device(LiveDevice)
        case group(String, [LiveDevice])
        var id: String {
            switch self {
            case .device(let device): device.id.uuidString
            case .group(let kind, _): "group:" + kind
            }
        }
    }

    var body: some View {
        NavigationStack {
            let devices = devices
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
                    ForEach(entries(devices)) { entry in
                        switch entry {
                        case .device(let device): row(device)
                        case .group(let kind, let members):
                            DisclosureGroup {
                                ForEach(members) { row($0) }
                            } label: {
                                LookalikeGroupLabel(kind: kind, members: members)
                            }
                        }
                    }
                } header: {
                    Text(devices.count == 1 ? "1 device" : "\(devices.count) devices")
                } footer: {
                    if app.followAddressChanges, app.live.addressChangesFollowed > 0 {
                        Text("Followed \(app.live.addressChangesFollowed) address \(app.live.addressChangesFollowed == 1 ? "change" : "changes") so far: those devices kept their row.")
                    }
                }
            }
            .overlay {
                if devices.isEmpty, app.scannerState == .ready, app.isScanning, search.isEmpty {
                    ContentUnavailableView("Listening…", systemImage: "antenna.radiowaves.left.and.right",
                                           description: Text("Devices appear here as soon as they advertise."))
                }
            }
            .searchable(text: $search, prompt: "Name, company, kind or ID")
            .navigationTitle("Nearby")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await app.toggleScanning() }
                    } label: {
                        Label(app.isScanning ? "Pause" : "Scan", systemImage: app.isScanning ? "pause.fill" : "play.fill")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showingHelp = true } label: { Label("Why devices come and go", systemImage: "questionmark.circle") }
                    Menu {
                        Picker("Sort by", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Group look-alikes", isOn: $groupLookalikes)
                        Toggle("Include devices that left", isOn: $showDeparted)
                        Toggle("Starred only", isOn: $starredOnly)
                    } label: {
                        Label("Sort and filter", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .navigationDestination(for: DeviceRoute.self) { DeviceDetailView(route: $0) }
            .sheet(item: $finding) { FinderView(trackID: $0.id) }
            .sheet(isPresented: $showingHelp) { NearbyHelpView() }
        }
    }

    private func row(_ device: LiveDevice) -> some View {
        NavigationLink(value: DeviceRoute.peripheral(device.id)) {
            DeviceRow(device: device)
        }
        .swipeActions(edge: .leading) {
            Button("Find", systemImage: "location.north.line") { finding = FindTarget(id: device.id) }.tint(.green)
        }
        .contextMenu {
            Button("Find this device", systemImage: "location.north.line") { finding = FindTarget(id: device.id) }
        }
    }
}

struct DeviceRow: View {
    let device: LiveDevice

    var body: some View {
        let quiet = Date().timeIntervalSince(device.lastSeen) > 15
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
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(device.category.rawValue + (device.badge?.categoryIsGuess ?? true ? " (guess)" : "")
                     + (device.addressChanges > 0 ? " · \(device.addressChanges + 1) addresses" : ""))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(DistanceEstimator.label(metres: device.estimatedMetres)).font(.subheadline.weight(.semibold).monospacedDigit())
                SignalBars(rssi: Int(device.smoothedRSSI))
                Text(quiet ? device.lastSeen.formatted(.relative(presentation: .numeric)) : "\(Int(device.smoothedRSSI)) dBm")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .opacity(quiet ? 0.5 : 1)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if device.name == nil, device.badge?.nickname == nil, let apple = AppleContinuity.kind(of: device.advertisement.manufacturerData) {
            return apple
        }
        return [device.id.short, Labels.company(device.advertisement.companyID)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The collapsed row for a group of nameless look-alikes.
struct LookalikeGroupLabel: View {
    let kind: String
    let members: [LiveDevice]

    var body: some View {
        let closest = members.min { $0.estimatedMetres < $1.estimatedMetres }
        HStack(spacing: 10) {
            CategoryIcon(category: closest?.category ?? .unknown)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(members.count) × \(kind)").font(.headline).lineLimit(2)
                Text("No names, so they can't be told apart. Tap to list them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let closest {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("closest").font(.caption2).foregroundStyle(.secondary)
                    Text(DistanceEstimator.label(metres: closest.estimatedMetres)).font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
        }
    }
}

/// Explains why the list fills up, in a crowd especially.
struct NearbyHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Why so many devices?") {
                    Text("Phones, AirPods, watches, laptops and many trackers switch to a new random Bluetooth address about every 15 minutes, on purpose, so they can't be tracked. iOS never shows apps the real address, so each switch looks like a brand-new device.")
                    Text("BLE Scanner follows those switches: when a new address appears just as an identical-looking one goes quiet, at about the same signal strength, it keeps the same row and profile. In a crowd of identical phones it can't always tell, and then it doesn't guess.")
                    Text("Devices with no name that look alike are grouped (\"12 × iPhone, iPad, Mac or Watch\"). A device disappears from the list a minute after it goes quiet; turn on \"Include devices that left\" to keep them for 5 minutes.")
                }
                Section("Distance") {
                    Text("Distance is estimated from signal strength, so it's a ballpark: walls, bodies, pockets and the device's own transmit power can make something seem two or three times nearer or farther than it is. \"Closest first\" sorts by the signal averaged over the last few seconds.")
                }
                Section("Finding a device") {
                    Text("Swipe right on a device (or long-press it) and choose Find. It beeps faster and higher as you get closer, and \"Find direction\" uses the compass while you turn on the spot to point where the signal is strongest.")
                }
            }
            .navigationTitle("How this works")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
