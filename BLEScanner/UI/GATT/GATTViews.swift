import BLECore
import SwiftUI

/// On the detail screen: the Connect button (always behind a confirmation)
/// and the last saved read.
struct ConnectSection: View {
    let profileID: UUID
    let live: LiveDevice?
    let snapshot: GATTSnapshot?
    @State private var confirming = false
    @State private var showExplorer = false

    var body: some View {
        Section {
            Button {
                confirming = true
            } label: {
                Label(live == nil ? "Connect (not in range)" : "Connect and explore…", systemImage: "link")
            }
            .disabled(live == nil)
            if let snapshot {
                NavigationLink {
                    SavedSnapshotView(snapshot: snapshot)
                } label: {
                    VStack(alignment: .leading) {
                        Text("Last read")
                        Text("\(snapshot.services.count) services, \(snapshot.characteristicCount) characteristics · \(snapshot.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Connect")
        } footer: {
            Text("Connecting shows what the device exposes: services (groups of values) and characteristics (single values you can read or subscribe to). The app only reads; it never changes anything on the device.")
        }
        .confirmationDialog("Connect to this device?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Connect") { showExplorer = true }
        } message: {
            Text("Connecting can trigger a pairing prompt and may briefly interrupt the device's own app.")
        }
        .navigationDestination(isPresented: $showExplorer) {
            if let live { GATTExplorerView(profileID: profileID, peripheralID: live.peripheralID) }
        }
    }
}

/// The GATT explorer: the tree of services, characteristics and descriptors, with values.
struct GATTExplorerView: View {
    @Environment(AppModel.self) private var app
    @State private var model: GATTModel
    @State private var message: String?

    init(profileID: UUID, peripheralID: UUID) {
        _model = State(initialValue: GATTModel(profileID: profileID, peripheralID: peripheralID))
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: model.phase.label)
                switch model.phase {
                case .connected:
                    Button("Read everything again") { Task { await model.readAll(app: app) } }
                    Button("Disconnect", role: .destructive) { Task { await model.disconnect(app: app) } }
                case .disconnected, .failed:
                    Button("Reconnect") { Task { await model.connect(app: app) } }
                default:
                    ProgressView()
                }
            } footer: {
                Text("Values read here are saved on the profile automatically. Live logs are only kept if you tap “Save this log”.")
            }
            ForEach(model.services) { service in
                Section {
                    ForEach(service.characteristics) { characteristic in
                        CharacteristicRow(characteristic: characteristic, model: model, onMessage: { message = $0 })
                    }
                    if service.characteristics.isEmpty { Text("No characteristics").foregroundStyle(.secondary) }
                } header: {
                    VStack(alignment: .leading) {
                        Text(Labels.service(service.uuid))
                        Text(service.uuid + (service.isPrimary ? "" : " · secondary")).font(.caption2.monospaced())
                    }
                }
            }
        }
        .navigationTitle("GATT explorer")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.connect(app: app) }
        .task {
            // Save notification values every few seconds while connected.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await model.saveIfNeeded(app: app)
            }
        }
        .onDisappear { Task { await model.disconnect(app: app) } }
        .alert("Note", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) {
        } message: { Text(message ?? "") }
    }
}

struct CharacteristicRow: View {
    let characteristic: GATTCharacteristicInfo
    let model: GATTModel
    let onMessage: (String) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let id = characteristic.id
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading) {
                    Text(Labels.characteristic(characteristic.uuid)).font(.subheadline.weight(.semibold))
                    Text(characteristic.uuid).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if model.busy.contains(id) { ProgressView() }
            }
            HStack {
                ForEach(characteristic.properties, id: \.self) { Tag($0.label, color: .secondary) }
            }
            if let error = characteristic.lastError {
                Label(error, systemImage: "lock.fill").font(.caption).foregroundStyle(.red)
            }
            if let value = characteristic.lastValue {
                ValueView(data: value)
            }
            if !characteristic.descriptors.isEmpty {
                Text("Descriptors: " + characteristic.descriptors.map { "\(Labels.descriptor($0.uuid)) (\($0.uuid))" }.joined(separator: ", "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                if characteristic.canRead {
                    Button("Read") { Task { await model.read(id, app: app) } }
                }
                if characteristic.canSubscribe {
                    Button(model.subscribed.contains(id) ? "Stop notifications" : "Subscribe") {
                        Task { await model.toggleSubscription(id, app: app) }
                    }
                }
                let count = model.logs[id]?.count ?? 0
                if count > 0 {
                    // A sheet, not a push: leaving the explorer screen disconnects.
                    Button("Log (\(count))") { showingLog = true }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
        .sheet(isPresented: $showingLog) {
            NavigationStack {
                ValueLogView(title: Labels.characteristic(characteristic.uuid), entries: model.logs[id] ?? []) {
                    Task {
                        let error = await model.saveLog(id, app: app)
                        onMessage(error ?? "Log saved on the profile.")
                    }
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingLog = false } } }
            }
        }
    }

    @State private var showingLog = false
}

/// One value shown several ways at once: hex, text and numbers side by side.
struct ValueView: View {
    let data: Data

    var body: some View {
        let value = ValueInterpreter.interpret(data)
        VStack(alignment: .leading, spacing: 3) {
            row("Hex", value.hex)
            if let text = value.text { row("Text", text) } else { row("ASCII", value.ascii) }
            if !value.numbers.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 2) {
                    ForEach(value.numbers) { number in
                        Text("\(number.label): \(number.value)").font(.caption2.monospaced())
                    }
                }
            }
        }
        .padding(6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func row(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top) {
            Text(label).font(.caption2).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            Text(text).font(.caption.monospaced()).textSelection(.enabled)
        }
    }
}

/// The live value viewer: every value received, newest first, with timestamps.
struct ValueLogView: View {
    let title: String
    let entries: [LogEntry]
    var onSave: (() -> Void)?

    var body: some View {
        List {
            if let onSave {
                Button("Save this log", systemImage: "square.and.arrow.down", action: onSave)
            }
            ForEach(Array(entries.reversed().enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.timestamp.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(2))))
                        .font(.caption).foregroundStyle(.secondary)
                    ValueView(data: entry.value)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The saved tree from the last connection, read-only.
struct SavedSnapshotView: View {
    let snapshot: GATTSnapshot

    var body: some View {
        List {
            Section {
                LabeledContent("Read on", value: snapshot.capturedAt.formatted(date: .abbreviated, time: .standard))
            }
            ForEach(snapshot.services) { service in
                Section("\(Labels.service(service.uuid)) · \(service.uuid)") {
                    ForEach(service.characteristics) { characteristic in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Labels.characteristic(characteristic.uuid)).font(.subheadline.weight(.semibold))
                            Text("\(characteristic.uuid) · \(characteristic.properties.map(\.label).joined(separator: ", "))")
                                .font(.caption2).foregroundStyle(.secondary)
                            if let error = characteristic.lastError {
                                Text(error).font(.caption).foregroundStyle(.red)
                            }
                            if let value = characteristic.lastValue { ValueView(data: value) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Last read")
        .navigationBarTitleDisplayMode(.inline)
    }
}
