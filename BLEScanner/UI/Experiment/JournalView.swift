import BLECore
import SwiftUI

/// E4: every write that was sent, newest first. For one device, or (nil) all.
struct JournalView: View {
    let profileID: UUID?
    @Environment(AppModel.self) private var app
    @State private var entries: [ExperimentInfo] = []
    @State private var search = ""
    @State private var characteristicFilter: CharacteristicRef?
    @State private var deviceFilter: UUID?
    @State private var confirmingDeleteAll = false

    private var filtered: [ExperimentInfo] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return entries.filter { info in
            (characteristicFilter == nil || info.record.target == characteristicFilter)
                && (deviceFilter == nil || info.profileID == deviceFilter)
                && (query.isEmpty || info.record.note.lowercased().contains(query)
                    || Hex.spaced(info.record.bytes).lowercased().contains(query))
        }
    }

    var body: some View {
        List {
            ForEach(filtered) { info in
                NavigationLink { JournalEntryView(info: info) } label: { JournalRow(info: info, showsDevice: profileID == nil) }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task {
                                await app.perform { try await $0.deleteExperiment(info.id) }
                                await reload()
                            }
                        }
                    }
            }
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("No experiments yet", systemImage: "book.closed",
                                       description: Text("Every write sent in experiment mode is recorded here, with what happened."))
            }
        }
        .searchable(text: $search, prompt: "Search notes or bytes")
        .navigationTitle("Experiment journal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let targets = Array(Set(entries.map(\.record.target))).sorted()
                    Picker("Characteristic", selection: $characteristicFilter) {
                        Text("All characteristics").tag(CharacteristicRef?.none)
                        ForEach(targets, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    if profileID == nil {
                        let devices = Dictionary(entries.map { ($0.profileID, $0.deviceLabel) }, uniquingKeysWith: { a, _ in a })
                        Picker("Device", selection: $deviceFilter) {
                            Text("All devices").tag(UUID?.none)
                            ForEach(devices.keys.sorted { devices[$0]! < devices[$1]! }, id: \.self) { Text(devices[$0]!).tag(Optional($0)) }
                        }
                    }
                    Divider()
                    Button("Delete all \(entries.count)…", systemImage: "trash", role: .destructive) { confirmingDeleteAll = true }
                        .disabled(entries.isEmpty)
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .confirmationDialog("Delete \(entries.count) journal entries?", isPresented: $confirmingDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                Task {
                    await app.perform { [profileID] in try await $0.deleteAllExperiments(profileID: profileID) }
                    await reload()
                }
            }
        } message: {
            Text("This can't be undone. Export a backup first if you might want them.")
        }
        .task(id: app.dataVersion) { await reload() }
    }

    private func reload() async {
        entries = (try? await app.persistence.experiments(profileID: profileID)) ?? []
    }
}

struct JournalRow: View {
    let info: ExperimentInfo
    let showsDevice: Bool

    var body: some View {
        let record = info.record
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: record.outcome.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(record.outcome.succeeded ? .green : .red)
                Text(Hex.spaced(record.bytes)).font(.subheadline.monospaced().weight(.semibold)).lineLimit(1)
                Spacer()
                Text(record.timestamp.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
            }
            Text((showsDevice ? info.deviceLabel + " · " : "") + Labels.characteristic(record.target.characteristicUUID))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if !record.tags.isEmpty || !record.note.isEmpty {
                Text((record.tags.map(\.rawValue) + [record.note]).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).lineLimit(2)
            }
        }
    }
}

/// One journal entry in full, with "Try again with these bytes".
struct JournalEntryView: View {
    let info: ExperimentInfo
    @Environment(AppModel.self) private var app
    @State private var prepared = false
    @State private var before: ValueSnapshot?
    @State private var after: ValueSnapshot?

    var body: some View {
        let record = info.record
        Form {
            Section("Write") {
                LabeledContent("Device", value: info.deviceLabel)
                LabeledContent("When", value: record.timestamp.formatted(date: .abbreviated, time: .standard))
                LabeledContent("Characteristic", value: record.target.label).font(.callout)
                LabeledContent("Service", value: "\(Labels.service(record.target.serviceUUID)) (\(record.target.serviceUUID))").font(.callout)
                VStack(alignment: .leading) {
                    Text("Bytes sent").font(.caption).foregroundStyle(.secondary)
                    ValueView(data: record.bytes)
                }
                LabeledContent("Write type", value: record.writeType.label)
                if let stepper = record.stepperSessionID {
                    LabeledContent("Stepper session", value: String(stepper.uuidString.prefix(8))).font(.callout.monospaced())
                }
            }
            Section("Write risk when sent") {
                RiskLabelView(assessment: record.risk)
                if record.acknowledgedUnknownRisk { Text("You ticked “I understand nobody has shown this is safe”.").font(.caption) }
            }
            Section("What happened") { ExperimentOutcomeView(record: record) }
            if let before, let after {
                Section {
                    NavigationLink("Compare the snapshots around it") { CompareView(before: before, after: after) }
                }
            }
            AnnotationSection(record: record)
            Section {
                Button("Try again with these bytes") {
                    app.writeDraft = WriteDraft(profileID: info.profileID, target: record.target, bytes: record.bytes,
                                                writeType: record.writeType)
                    prepared = true
                }
            } footer: {
                Text(prepared
                     ? "Ready. Connect to the device (its page → Connect and explore): the write panel opens filled in. Nothing is sent until you confirm."
                     : "Opens the write panel filled in with these bytes the next time you connect. It never sends by itself.")
            }
        }
        .navigationTitle("Experiment")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let id = record.beforeSnapshotID { before = try? await app.persistence.snapshot(id) }
            if let id = record.afterSnapshotID { after = try? await app.persistence.snapshot(id) }
        }
    }
}
