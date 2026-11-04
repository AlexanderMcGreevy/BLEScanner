import BLECore
import SwiftUI

/// Every saved profile, in range or not, plus suggested duplicates to merge.
struct ProfilesView: View {
    @Environment(AppModel.self) private var app
    @State private var profiles: [ProfileSummary] = []
    @State private var suggestions: [MergeSuggestionInfo] = []
    @State private var search = ""
    @State private var starredOnly = false
    @AppStorage("profiles.showPassersBy") private var showPassersBy = false
    @State private var pendingDelete: ProfileSummary?
    @State private var errorMessage: String?

    private var filtered: [ProfileSummary] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return profiles.filter { profile in
            (!starredOnly || profile.isStarred) && (showPassersBy || !query.isEmpty || !profile.isPasserBy)
                && (query.isEmpty || [profile.displayName, profile.name ?? "", profile.category.rawValue,
                                      Labels.company(profile.companyID) ?? "", profile.id.uuidString]
                    .contains { $0.lowercased().contains(query) })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !suggestions.isEmpty, search.isEmpty {
                    Section {
                        ForEach(suggestions) { MergeSuggestionRow(info: $0) }
                    } header: {
                        Text("Possibly the same device")
                    } footer: {
                        Text("Devices that change their address are combined automatically while scanning; these are other look-alikes worth a check. Every merge can be undone from the device's page.")
                    }
                }
                Section {
                    ForEach(filtered) { profile in
                        NavigationLink(value: DeviceRoute.profile(profile.id)) { ProfileRow(profile: profile) }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = profile }
                            }
                    }
                } header: {
                    Text(filtered.count == 1 ? "1 profile" : "\(filtered.count) profiles")
                } footer: {
                    let hidden = profiles.filter(\.isPasserBy).count
                    if !showPassersBy, hidden > 0, search.isEmpty {
                        Button("Show \(hidden) passers-by") { showPassersBy = true }
                            .font(.footnote)
                    } else if hidden > 0 {
                        Text("Passers-by: devices heard for under 5 minutes that you haven't starred or edited. They are removed after a day.")
                    }
                }
            }
            .overlay {
                if profiles.isEmpty {
                    ContentUnavailableView("No profiles yet", systemImage: "list.star",
                                           description: Text("Every device the app hears gets a profile automatically."))
                }
            }
            .searchable(text: $search, prompt: "Search profiles")
            .navigationTitle("Profiles")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Toggle(isOn: $starredOnly) { Label("Starred only", systemImage: starredOnly ? "star.fill" : "star") }
                        .toggleStyle(.button)
                    Menu {
                        Toggle("Show passers-by", isOn: $showPassersBy)
                    } label: {
                        Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .navigationDestination(for: DeviceRoute.self) { DeviceDetailView(route: $0) }
            .confirmationDialog("Delete this profile?", isPresented: .init(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { profile in
                Button("Delete \(profile.displayName)", role: .destructive) {
                    Task {
                        errorMessage = await app.perform { try await $0.deleteProfile(profile.id) }
                        await reload()
                    }
                }
            } message: { _ in
                Text("Its sightings, notes, saved reads and addresses are deleted too. This can't be undone.")
            }
            .alert("Something went wrong", isPresented: .init(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            } message: { Text(errorMessage ?? "") }
            .task(id: app.dataVersion) {
                while !Task.isCancelled {
                    await reload()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    private func reload() async {
        profiles = (try? await app.persistence.profileSummaries()) ?? []
        suggestions = (try? await app.persistence.mergeSuggestions()) ?? []
    }
}

struct ProfileRow: View {
    let profile: ProfileSummary

    var body: some View {
        HStack(spacing: 10) {
            CategoryIcon(category: profile.category)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.displayName).font(.headline).lineLimit(1)
                    if profile.isStarred { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                }
                Text("Seen \(profile.sightingCount)× · last \(profile.lastSeen.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
                if profile.peripheralIDs.count > 1 {
                    Text("\(profile.peripheralIDs.count) addresses combined").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct MergeSuggestionRow: View {
    let info: MergeSuggestionInfo
    @Environment(AppModel.self) private var app
    @State private var confirming = false
    @State private var reviewingPin = false
    @State private var coveredIDs: [UUID] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("“\(info.keepLabel)” and “\(info.absorbLabel)”").font(.subheadline.weight(.semibold))
            Text(info.suggestion.reason).font(.caption).foregroundStyle(.secondary)
            if info.involvesPinned {
                Label("One of these is “My device”", systemImage: "pin.fill").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Merge…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                Button("Not the same") {
                    Task { await app.perform { try await $0.dismissMerge(info.suggestion.keep, info.suggestion.absorb) } }
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
        .confirmationDialog("Merge these profiles?", isPresented: $confirming, titleVisibility: .visible) {
            if info.involvesPinned {
                // A pinned profile merged with an unpinned one: defaults to unpinned.
                Button("Merge, not pinned") { merge(keepPinned: false) }
                Button("Merge and keep “My device”…") {
                    Task {
                        let keep = (try? await app.persistence.peripheralIDs(of: info.suggestion.keep)) ?? []
                        let absorb = (try? await app.persistence.peripheralIDs(of: info.suggestion.absorb)) ?? []
                        coveredIDs = keep + absorb
                        reviewingPin = true
                    }
                }
            } else {
                Button("Merge into “\(info.keepLabel)”") { merge(keepPinned: nil) }
            }
        } message: {
            Text(info.involvesPinned
                 ? "One of these is pinned as “My device”. After merging, the result is not pinned unless you choose to keep the pin."
                 : "The newer profile's sightings, notes and addresses move into the older one. You can undo this later.")
        }
        .alert("Keep “My device” on the merged profile?", isPresented: $reviewingPin) {
            Button("Keep pinned", role: .destructive) { merge(keepPinned: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Experiment mode will be able to write to all of these:\n\n“\(info.keepLabel)”\n“\(info.absorbLabel)”\n\n"
                 + coveredIDs.map(\.uuidString).joined(separator: "\n")
                 + "\n\nOnly keep the pin if every one of these is your device.")
        }
    }

    private func merge(keepPinned: Bool?) {
        Task {
            await app.perform { [info] in
                try await $0.merge(keep: info.suggestion.keep, absorb: info.suggestion.absorb, keepPinned: keepPinned)
            }
        }
    }
}
