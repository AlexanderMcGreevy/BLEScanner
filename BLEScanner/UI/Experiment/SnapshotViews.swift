import BLECore
import SwiftUI

/// E3: saved snapshots for one device. Pick two to compare.
struct SnapshotListView: View {
    let profileID: UUID
    @Environment(AppModel.self) private var app
    @State private var snapshots: [SnapshotInfo] = []
    @State private var selection: [UUID] = []
    @State private var comparing = false

    var body: some View {
        List {
            Section {
                if snapshots.count >= 2 {
                    Button("Compare the latest two") {
                        selection = [snapshots[1].id, snapshots[0].id]
                        comparing = true
                    }
                }
                if selection.count == 2 {
                    Button("Compare the two selected") { comparing = true }
                }
            } footer: {
                Text("Tap two snapshots to select them. Comparing lists only the characteristics whose value changed.")
            }
            Section("\(snapshots.count) snapshots") {
                ForEach(snapshots) { info in
                    Button { toggle(info.id) } label: {
                        HStack {
                            Image(systemName: selection.contains(info.id) ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                Text(info.snapshot.label.title)
                                Text("\(info.snapshot.takenAt.formatted(date: .abbreviated, time: .standard)) · \(info.snapshot.readableCount) values")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task {
                                await app.perform { try await $0.deleteSnapshot(info.id) }
                                await reload()
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if snapshots.isEmpty {
                ContentUnavailableView("No snapshots yet", systemImage: "camera.metering.matrix",
                                       description: Text("Connect to the device and tap “Take snapshot”."))
            }
        }
        .navigationTitle("Snapshots")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $comparing) {
            if selection.count == 2, let a = snapshots.first(where: { $0.id == selection[0] })?.snapshot,
               let b = snapshots.first(where: { $0.id == selection[1] })?.snapshot {
                let (older, newer) = a.takenAt <= b.takenAt ? (a, b) : (b, a)
                CompareView(before: older, after: newer)
            }
        }
        .task(id: app.dataVersion) { await reload() }
    }

    private func toggle(_ id: UUID) {
        if let index = selection.firstIndex(of: id) { selection.remove(at: index) } else {
            selection.append(id)
            if selection.count > 2 { selection.removeFirst() }
        }
    }

    private func reload() async {
        snapshots = (try? await app.persistence.snapshots(profileID: profileID)) ?? []
    }
}

/// What changed between two snapshots, with the changed bytes highlighted.
struct CompareView: View {
    let before: ValueSnapshot
    let after: ValueSnapshot

    var body: some View {
        let changes = SnapshotComparison.compare(before, after)
        List {
            Section {
                LabeledContent("Before", value: "\(before.label.title), \(before.takenAt.formatted(date: .omitted, time: .standard))")
                LabeledContent("After", value: "\(after.label.title), \(after.takenAt.formatted(date: .omitted, time: .standard))")
                LabeledContent("Gap", value: Duration.seconds(after.takenAt.timeIntervalSince(before.takenAt))
                    .formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))
            }
            Section {
                if changes.isEmpty {
                    Text("Nothing changed in the readable values.").foregroundStyle(.secondary)
                }
                ForEach(changes) { change in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Labels.characteristic(change.target.characteristicUUID)).font(.subheadline.weight(.semibold))
                        Text(change.target.characteristicUUID + (change.target.instanceIndex > 0 ? " #\(change.target.instanceIndex + 1)" : ""))
                            .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                Text("Before").font(.caption2).foregroundStyle(.secondary)
                                HighlightedHex(data: change.before, highlight: change.changedIndices)
                            }
                            Spacer()
                            VStack(alignment: .leading) {
                                Text("After").font(.caption2).foregroundStyle(.secondary)
                                HighlightedHex(data: change.after, highlight: change.changedIndices)
                            }
                        }
                        Text(change.summary).font(.caption).foregroundStyle(.orange)
                    }
                }
            } header: {
                Text(changes.count == 1 ? "1 characteristic changed" : "\(changes.count) characteristics changed")
            }
            if !after.notifications.isEmpty {
                Section("Notifications in between") {
                    ForEach(Array(after.notifications.enumerated()), id: \.offset) { _, notification in
                        HStack {
                            Text(notification.timestamp.formatted(.dateTime.hour().minute().second()))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(Labels.characteristic(notification.target.characteristicUUID)).font(.caption)
                            Spacer()
                            Text(Hex.spaced(notification.value)).font(.caption.monospaced())
                        }
                    }
                }
            }
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Learning without writing: snapshot, press a button on the device, snapshot again, compare.
struct ButtonPressTestView: View {
    enum Step { case ready, takingBefore, waitingForPress, takingAfter, done }

    let model: GATTModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.ready
    @State private var before: ValueSnapshot?
    @State private var after: ValueSnapshot?
    @State private var pressedAt: Date?

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .ready:
                    List {
                        Section {
                            Label("Take a “before” snapshot of every readable value", systemImage: "1.circle")
                            Label("Press one button on the device (or open its door)", systemImage: "2.circle")
                            Label("Take an “after” snapshot and see what changed", systemImage: "3.circle")
                        } footer: {
                            Text("This only reads, so it needs neither experiment mode nor a pin. Subscribing to notifications first also catches values the device only pushes.")
                        }
                        Section {
                            if model.subscribed.isEmpty {
                                Button("Subscribe to all notifications first") { Task { await model.subscribeAll(app: app) } }
                            }
                            Button("Take the “before” snapshot") { Task { await takeBefore() } }
                                .disabled(!model.isConnected)
                        }
                    }
                case .takingBefore, .takingAfter:
                    ProgressView(step == .takingBefore ? "Reading every value…" : "Reading again…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .waitingForPress:
                    VStack(spacing: 20) {
                        Image(systemName: "hand.point.up.left.fill").font(.system(size: 56)).foregroundStyle(.tint)
                        Text("Now press one button on the device").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                        Text("Note which button you pressed. Then come back and tap Done.").foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Done, I pressed it") { Task { await takeAfter() } }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    .padding()
                case .done:
                    if let before, let after { CompareView(before: before, after: after) }
                }
            }
            .navigationTitle("Button-press test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } }
                if step == .done {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Try another button") {
                            step = .ready
                            before = nil
                            after = nil
                        }
                    }
                }
            }
        }
    }

    private func takeBefore() async {
        step = .takingBefore
        before = await model.takeSnapshot(.beforeButton, app: app)
        pressedAt = Date()
        step = before == nil ? .ready : .waitingForPress
    }

    private func takeAfter() async {
        step = .takingAfter
        after = await model.takeSnapshot(.afterButton, app: app, notificationsSince: before?.takenAt ?? pressedAt)
        step = after == nil ? .ready : .done
    }
}
