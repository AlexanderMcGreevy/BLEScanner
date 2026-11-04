import BLECore
import SwiftUI

/// Screen 2: everything known about one device.
struct DeviceDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: DetailModel
    @State private var errorMessage: String?
    @State private var finding: FindTarget?

    init(route: DeviceRoute) {
        _model = State(initialValue: DetailModel(route: route))
    }

    var body: some View {
        let live = model.liveDevice(in: app.live)
        Group {
            if let detail = model.detail, let profileID = model.profileID {
                List {
                    DetailHeaderSection(detail: detail, live: live, onError: show)
                    if let live {
                        Section {
                            Button { finding = FindTarget(id: live.id) } label: {
                                Label("Find this device", systemImage: "location.north.line")
                            }
                        } footer: {
                            Text("\(live.proximity.rawValue), \(DistanceEstimator.label(metres: live.estimatedMetres)) (a rough estimate from signal strength).")
                        }
                    }
                    BroadcastSection(advertisement: live?.advertisement ?? model.advertisements(live: nil).last,
                                     peripheralName: live?.peripheralName, rssi: live?.rssi, isLive: live != nil)
                    ByteChangesSection(trackers: model.trackers(live: live))
                    SignalSection(live: live?.rssiHistory ?? [], stored: model.history?.rssiPoints ?? [])
                    ConnectSection(profileID: profileID, live: live, snapshot: detail.core.gattSnapshot)
                    ExperimentsSection(profileID: profileID, isPinned: detail.core.isPinned)
                    if detail.core.isPinned { KnownCommandsSection(detail: detail, onError: show) }
                    AddressSection(profileID: profileID, accepted: detail.addresses,
                                   candidates: model.addressCandidates(live: live), onError: show)
                    HistorySection(summary: detail.summary, history: model.history)
                    PresenceSection(history: model.history)
                    NotesSection(profileID: profileID, notes: detail.core.notes, onError: show)
                    SavedLogsSection(logs: detail.savedLogs, onError: show)
                    MergeSection(detail: detail, onError: show)
                    ExportDeleteSection(summary: detail.summary, onDeleted: { dismiss() }, onError: show)
                }
                .refreshable {
                    await model.reloadDetail(app: app)
                    await model.reloadHistory(app: app)
                }
            } else if model.isMissing {
                ContentUnavailableView("Profile not found", systemImage: "questionmark.folder",
                                       description: Text("It may have been deleted or merged."))
            } else {
                ProgressView("Loading…")
            }
        }
        .sheet(item: $finding) { FinderView(trackID: $0.id) }
        .navigationTitle(model.detail?.summary.displayName ?? live?.displayName ?? "Device")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.dataVersion) { await model.run(app: app) }
        .onAppear { if let id = model.profileID { app.setOpenProfile(id) } }
        .onDisappear { app.setOpenProfile(nil) }
        .alert("Something went wrong", isPresented: .init(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
        } message: { Text(errorMessage ?? "") }
    }

    private func show(_ message: String?) {
        if let message { errorMessage = message }
    }
}

// MARK: Header: name, star, category

struct DetailHeaderSection: View {
    let detail: ProfileDetail
    let live: LiveDevice?
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app
    @State private var nickname = ""

    var body: some View {
        let id = detail.summary.id
        Section {
            HStack {
                CategoryIcon(category: detail.summary.category)
                VStack(alignment: .leading) {
                    Text(detail.fingerprint.name ?? "No advertised name").font(.headline)
                    Text(live.map { "In range · \($0.rssi) dBm · \($0.packetCount) packets" } ?? "Not in range right now")
                        .font(.caption).foregroundStyle(live == nil ? .secondary : Color.green)
                }
                Spacer()
                Button {
                    Task { onError(await app.perform { try await $0.setStarred(!detail.core.isStarred, for: id) }) }
                } label: {
                    Image(systemName: detail.core.isStarred ? "star.fill" : "star")
                        .font(.title2).foregroundStyle(.yellow)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(detail.core.isStarred ? "Unstar" : "Star")
            }
            PinRow(detail: detail, live: live, onError: onError)
            TextField("Nickname", text: $nickname)
                .submitLabel(.done)
                .onSubmit { Task { onError(await app.perform { [nickname] in try await $0.setNickname(nickname, for: id) }) } }
            Picker("Category", selection: Binding(
                get: { detail.core.categoryOverride },
                set: { newValue in Task { onError(await app.perform { try await $0.setCategoryOverride(newValue, for: id) }) } }
            )) {
                Text("Guess: \(detail.categoryGuess.rawValue)").tag(DeviceCategory?.none)
                ForEach(DeviceCategory.allCases) { Text($0.rawValue).tag(Optional($0)) }
            }
        } footer: {
            Text("Starred devices are kept forever and logged more often. “My device” is the pin experiment mode needs before it can send anything. The category is a guess unless you pick one.")
        }
        .onAppear { nickname = detail.core.nickname ?? "" }
        .onChange(of: detail.core.nickname) { _, new in nickname = new ?? "" }
    }
}

// MARK: Notes

struct NotesSection: View {
    let profileID: UUID
    let notes: String
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var loaded = false
    @FocusState private var focused: Bool

    var body: some View {
        Section("Notes") {
            TextEditor(text: $text)
                .frame(minHeight: 90)
                .focused($focused)
                .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
            if text != notes, loaded {
                Button("Save notes") { save() }
            }
        }
        .onAppear {
            if !loaded { text = notes; loaded = true }
        }
        .onDisappear { save() }
    }

    private func save() {
        guard loaded, text != notes else { return }
        let value = text
        Task { onError(await app.perform { try await $0.setNotes(value, for: profileID) }) }
    }
}
