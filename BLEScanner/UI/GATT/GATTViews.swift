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
            // On the row, not the section: a dialog on a section takes on the header's capitals.
            .confirmationDialog("Connect to this device?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Connect") { showExplorer = true }
            } message: {
                Text("Connecting can trigger a pairing prompt and may briefly interrupt the device's own app.")
            }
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
            Text("Connecting shows what the device exposes: services (groups of values) and characteristics (single values you can read or subscribe to). The app only reads, unless you turn on Experiment mode and mark the device “My device”.")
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
    @State private var writing: WritePanelTarget?
    @State private var buttonTest = false
    @State private var showingSnapshots = false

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
            if model.isConnected {
                Section {
                    Button { Task { await snapshot() } } label: { Label("Take snapshot", systemImage: "camera.metering.matrix") }
                        .disabled(model.isSnapshotting)
                    Button { buttonTest = true } label: { Label("Button-press test…", systemImage: "hand.point.up.left") }
                    Button { showingSnapshots = true } label: { Label("Snapshots and compare", systemImage: "square.split.2x1") }
                    Button { Task { await model.subscribeAll(app: app) } } label: {
                        Label("Subscribe to all notifications", systemImage: "bell")
                    }
                    ExperimentStatusView(modeOn: app.experimentModeOn, pinned: model.isPinned, connected: model.isConnected)
                } header: {
                    Text("Experiments")
                } footer: {
                    Text("A snapshot reads every value at once. The button-press test takes one, waits while you press a button on the device, takes another and shows what changed. Neither writes anything.")
                }
            }
            ForEach(model.services) { service in
                Section {
                    ForEach(service.characteristics) { characteristic in
                        CharacteristicRow(characteristic: characteristic, model: model, onMessage: { message = $0 },
                                          onWrite: { writing = WritePanelTarget(id: characteristic.id) })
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
        .task(id: app.dataVersion) { await model.refreshPin(app: app) }
        // "Try again" from the journal (or a known command) opens the panel filled in. It never sends.
        .onChange(of: model.isConnected) { openDraftIfAny() }
        .sheet(item: $writing) { target in
            WritePanelView(model: model, characteristicID: target.id, prefill: target.prefill, prefillType: target.prefillType)
        }
        .sheet(isPresented: $buttonTest) { ButtonPressTestView(model: model) }
        .sheet(isPresented: $showingSnapshots) {
            NavigationStack {
                SnapshotListView(profileID: model.profileID)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSnapshots = false } } }
            }
        }
        .alert("Note", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) {
        } message: { Text(message ?? "") }
    }
}

/// Which characteristic the write panel is for, and anything to fill in.
struct WritePanelTarget: Identifiable {
    let id: String
    var prefill: Data?
    var prefillType: WriteType?
}

extension GATTExplorerView {
    private func snapshot() async {
        let snapshot = await model.takeSnapshot(.manual, app: app)
        message = snapshot.map { "Saved a snapshot of \($0.readableCount) values. Take another later and compare them under “Snapshots and compare”." }
            ?? "Couldn't take a snapshot."
    }

    private func openDraftIfAny() {
        guard model.isConnected, let draft = app.writeDraft, draft.profileID == model.profileID else { return }
        app.writeDraft = nil
        if let id = model.characteristicID(for: draft.target) {
            writing = WritePanelTarget(id: id, prefill: draft.bytes, prefillType: draft.writeType)
        } else {
            message = "That characteristic isn't on this connection, so the saved bytes couldn't be filled in."
        }
    }
}

struct CharacteristicRow: View {
    let characteristic: GATTCharacteristicInfo
    let model: GATTModel
    let onMessage: (String) -> Void
    var onWrite: (() -> Void)?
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
            if let description = characteristic.userDescription {
                Text("The device calls it “\(description)”").font(.caption)
            }
            HStack {
                ForEach(characteristic.properties, id: \.self) { Tag($0.label, color: .secondary) }
            }
            if let target = model.refs[id], let firmware = FirmwareBlocklist.match(target) {
                Label("Firmware update (\(firmware.name)): can permanently damage the device", systemImage: "exclamationmark.octagon.fill")
                    .font(.caption).foregroundStyle(.red)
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
                if characteristic.canWrite, let onWrite {
                    Button("Write…", systemImage: "square.and.pencil", action: onWrite)
                        .tint(.orange)
                        .disabled(!app.experimentModeOn || !model.isPinned || !model.isConnected)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if characteristic.canWrite, onWrite != nil,
               let missing = ExperimentStatusView.missing(modeOn: app.experimentModeOn, pinned: model.isPinned, connected: model.isConnected) {
                Text("Writable. " + missing).font(.caption2).foregroundStyle(.secondary)
            }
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
