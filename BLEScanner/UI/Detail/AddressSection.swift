import BLECore
import SwiftUI

/// Part 2, Route A: hardware addresses found inside what the device broadcasts or exposes.
struct AddressSection: View {
    let profileID: UUID
    let accepted: [BackupAddress]
    let candidates: [AddressCandidate]
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        Section {
            ForEach(accepted) { address in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(address.address).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Tag(address.confidence.rawValue, color: .green)
                    }
                    Text("\(address.type.label)\(address.type.rotates ? " · rotates" : "") · \(address.source.label)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(address.detail).font(.caption2).foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        Task { onError(await app.perform { try await $0.deleteAddress(address.id) }) }
                    }
                }
            }
            ForEach(candidates) { candidate in
                CandidateRow(candidate: candidate,
                             accept: { accept(candidate) },
                             dismiss: { Task { onError(await app.perform { try await $0.dismissAddressCandidate(candidate.display, for: profileID) }) } })
            }
            if accepted.isEmpty, candidates.isEmpty {
                Text("No address found in this device's data.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Hardware address")
        } footer: {
            Text("iOS hides real Bluetooth addresses. Some devices include theirs inside their own data, which this looks for. Nothing found this way is ever certain; accept a candidate only if it makes sense to you. Devices that rotate their address on purpose (AirTags, iPhones, AirPods) have no stable address to find.")
        }
    }

    private func accept(_ candidate: AddressCandidate) {
        var detail = candidate.field
        if let range = candidate.byteRange { detail += ", bytes \(range.lowerBound)–\(range.upperBound - 1)" }
        if candidate.reversedInField { detail += ", reversed" }
        detail += ". " + candidate.reason
        let address = BackupAddress(id: UUID(), address: candidate.display, type: candidate.inferredType, source: candidate.source,
                                    confidence: candidate.confidence, recordedAt: Date(), detail: detail)
        Task { onError(await app.perform { try await $0.acceptAddress(address, for: profileID) }) }
    }
}

private struct CandidateRow: View {
    let candidate: AddressCandidate
    let accept: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(candidate.display).font(.system(.body, design: .monospaced))
                Spacer()
                Tag(candidate.confidence.rawValue, color: candidate.confidence == .likely ? .blue : .secondary)
            }
            Text("\(candidate.field)\(candidate.byteRange.map { ", bytes \($0.lowerBound)–\($0.upperBound - 1)" } ?? "")\(candidate.reversedInField ? ", reversed" : "")")
                .font(.caption)
            Text(candidate.reason).font(.caption).foregroundStyle(.secondary)
            if let vendor = candidate.vendor { Text("Vendor prefix: \(vendor)").font(.caption2).foregroundStyle(.secondary) }
            HStack {
                Button("Accept", action: accept).buttonStyle(.borderedProminent)
                Button("Dismiss", action: dismiss).buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

/// Merge suggestions involving this profile, and earlier merges that can be undone.
struct MergeSection: View {
    let detail: ProfileDetail
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        if !detail.suggestions.isEmpty || !detail.merges.isEmpty || detail.summary.peripheralIDs.count > 1 {
            Section {
                ForEach(detail.suggestions) { MergeSuggestionRow(info: $0) }
                ForEach(detail.merges) { merge in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Merged “\(merge.absorbedLabel)”")
                            Text(merge.mergedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Undo") {
                            Task { onError(await app.perform { try await $0.undoMerge(merge.id) }) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if detail.summary.peripheralIDs.count > 1 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iOS IDs in this profile").font(.subheadline)
                        ForEach(detail.summary.peripheralIDs, id: \.self) { id in
                            Text(id.uuidString).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
            } header: {
                Text("Duplicates and merges")
            }
        }
    }
}

/// Saved live-value logs.
struct SavedLogsSection: View {
    let logs: [BackupSavedLog]
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        if !logs.isEmpty {
            Section("Saved value logs") {
                ForEach(logs) { log in
                    NavigationLink {
                        ValueLogView(title: Labels.characteristic(log.characteristicUUID), entries: log.entries)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(Labels.characteristic(log.characteristicUUID))
                            Text("\(log.entries.count) values · saved \(log.savedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            Task { onError(await app.perform { try await $0.deleteSavedLog(log.id) }) }
                        }
                    }
                }
            }
        }
    }
}

/// Export this device, or delete it.
struct ExportDeleteSection: View {
    let summary: ProfileSummary
    let onDeleted: () -> Void
    let onError: (String?) -> Void
    @Environment(AppModel.self) private var app
    @State private var confirmingDelete = false

    var body: some View {
        Section {
            let name = ExportFiles.baseName(summary.displayName)
            ShareLink(item: BackupJSONFile(persistence: app.persistence, profileID: summary.id, baseName: name),
                      preview: SharePreview("\(summary.displayName) (JSON)")) {
                Label("Export this device (JSON)", systemImage: "square.and.arrow.up")
            }
            ShareLink(item: SightingsCSVFile(persistence: app.persistence, profileID: summary.id, baseName: name),
                      preview: SharePreview("\(summary.displayName) sightings (CSV)")) {
                Label("Export sightings (CSV)", systemImage: "tablecells")
            }
            Button("Delete this profile", role: .destructive) { confirmingDelete = true }
        } header: {
            Text("Export and delete")
        }
        .confirmationDialog("Delete \(summary.displayName)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    let error = await app.perform { try await $0.deleteProfile(summary.id) }
                    if let error { onError(error) } else { onDeleted() }
                }
            }
        } message: {
            Text("Its sightings, notes, saved reads and addresses are deleted too. This can't be undone. If the device is still nearby it will get a new, empty profile.")
        }
    }
}
