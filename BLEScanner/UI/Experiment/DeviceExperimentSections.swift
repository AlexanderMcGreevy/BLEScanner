import BLECore
import SwiftUI

/// On the device page: the journal and snapshots for this device.
struct ExperimentsSection: View {
    let profileID: UUID
    let isPinned: Bool
    @Environment(AppModel.self) private var app
    @State private var entryCount = 0
    @State private var snapshotCount = 0

    var body: some View {
        Section {
            NavigationLink { JournalView(profileID: profileID) } label: {
                LabeledContent("Experiment journal", value: "\(entryCount)")
            }
            NavigationLink { SnapshotListView(profileID: profileID) } label: {
                LabeledContent("Snapshots", value: "\(snapshotCount)")
            }
        } header: {
            Text("Experiments")
        } footer: {
            Text(isPinned
                 ? "Snapshots and button-press tests are on the connection screen (Connect and explore). Writing also needs Experiment mode on."
                 : "Snapshots and button-press tests are on the connection screen. Writing needs Experiment mode and the “My device” pin.")
        }
        .task(id: app.dataVersion) { await reload() }
    }

    private func reload() async {
        entryCount = (try? await app.persistence.experimentCount(profileID: profileID)) ?? 0
        snapshotCount = (try? await app.persistence.snapshotCount(profileID: profileID)) ?? 0
    }
}

/// On a pinned device's page: commands the device's own app is known to send.
/// Writes of exactly these bytes are labelled "seen exactly".
struct KnownCommandsSection: View {
    let detail: ProfileDetail
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app
    @State private var adding = false

    var body: some View {
        Section {
            ForEach(detail.core.knownCommands) { command in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Hex.spaced(command.bytes)).font(.subheadline.monospaced().weight(.semibold))
                    Text(command.target.label).font(.caption).foregroundStyle(.secondary)
                    if !command.note.isEmpty { Text(command.note).font(.caption) }
                    Text(command.source == .capture ? "From a capture" : "Entered by hand").font(.caption2).foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task { onError(await app.perform { [id = detail.summary.id] in try await $0.deleteKnownCommand(command.id, from: id) }) }
                    }
                }
                .contextMenu {
                    Button("Load into the write panel", systemImage: "square.and.pencil") {
                        app.writeDraft = WriteDraft(profileID: detail.summary.id, target: command.target, bytes: command.bytes,
                                                    writeType: .withResponse)
                    }
                }
            }
            Button("Add a known command…") { adding = true }
                .disabled(detail.core.gattSnapshot == nil)
                .sheet(isPresented: $adding) {
                    if let snapshot = detail.core.gattSnapshot {
                        AddKnownCommandView(services: snapshot.services) { command in
                            Task { onError(await app.perform { [id = detail.summary.id] in try await $0.addKnownCommand(command, to: id) }) }
                        }
                    }
                }
        } header: {
            Text("Known commands")
        } footer: {
            Text(detail.core.gattSnapshot == nil
                 ? "Connect once first, so the app knows this device's characteristics."
                 : "Commands the device's own app sends, for example copied from a Wireshark capture on a Mac. Long-press one to load it into the write panel (it never sends by itself).")
        }
    }
}

struct AddKnownCommandView: View {
    let services: [GATTServiceInfo]
    let onAdd: (KnownCommand) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: CharacteristicRef?
    @State private var hex = ""
    @State private var note = ""

    private var writable: [(CharacteristicRef, String)] {
        let refs = CharacteristicRef.refs(in: services)
        return services.flatMap(\.characteristics).filter(\.canWrite).compactMap { characteristic in
            refs[characteristic.id].map { ($0, characteristic.userDescription ?? $0.label) }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Characteristic", selection: $target) {
                    Text("Choose…").tag(CharacteristicRef?.none)
                    ForEach(writable, id: \.0) { Text($0.1).tag(Optional($0.0)) }
                }
                TextField("Bytes in hex", text: $hex).font(.body.monospaced()).autocorrectionDisabled()
                if case .failure(let problem) = HexInput.parse(hex), !hex.isEmpty {
                    Text(problem.message).font(.caption).foregroundStyle(.red)
                }
                TextField("What it does (e.g. “Start button”)", text: $note)
            }
            .navigationTitle("Known command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if let target, let bytes = try? HexInput.parse(hex).get() {
                            onAdd(KnownCommand(target: target, bytes: bytes, note: note, source: .enteredByHand))
                            dismiss()
                        }
                    }
                    .disabled(target == nil || (try? HexInput.parse(hex).get()) == nil)
                }
            }
        }
    }
}
