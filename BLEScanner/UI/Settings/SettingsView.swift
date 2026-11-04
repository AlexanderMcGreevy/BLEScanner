import BLECore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var stats: StorageStats?
    @State private var importing = false
    @State private var confirmCleanup = false
    @State private var confirmDeleteAll = false
    @State private var journalCount = 0
    @State private var message: String?

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                Section {
                    Toggle("Keep screen on while scanning", isOn: $app.keepScreenAwake)
                    Toggle("Combine devices that change address", isOn: $app.followAddressChanges)
                    LabeledContent("Bluetooth", value: app.scannerState.message ?? "Ready")
                    LabeledContent("Location", value: app.location.authorizationLabel)
                    Button("Open iOS Settings for this app") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } header: {
                    Text("Scanning")
                } footer: {
                    Text("iOS only lets apps scan freely while they are on screen, so the app scans while open. Times it wasn't open show as “not scanning” on timelines.\n\nPhones, AirPods and watches switch to a new random address about every 15 minutes. With “Combine devices that change address” on, a new address that appears just as a look-alike goes quiet joins that device instead of becoming a new one. Wrong guesses can be split off on the device's page.")
                }

                ExperimentSettingsSection()

                Section {
                    if let stats {
                        LabeledContent("Profiles", value: "\(stats.profiles)")
                        LabeledContent("Stored sightings", value: "\(stats.sightings)")
                        LabeledContent("Distinct broadcasts", value: "\(stats.payloads)")
                        LabeledContent("Space used", value: Labels.bytes(stats.bytesOnDisk))
                    } else {
                        ProgressView()
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Sightings of unstarred devices are deleted after 7 days. Profiles seen only briefly (fewer than 5 sightings, not seen for 24 hours) are removed automatically, unless starred or holding a nickname, notes, a category, a GATT read, a saved log, an address or a merge.")
                }

                Section {
                    ShareLink(item: BackupJSONFile(persistence: app.persistence, profileID: nil, baseName: ExportFiles.baseName("all")),
                              preview: SharePreview("BLE Scanner backup (JSON)")) {
                        Label("Export everything (JSON)", systemImage: "square.and.arrow.up")
                    }
                    ShareLink(item: SightingsCSVFile(persistence: app.persistence, profileID: nil, baseName: ExportFiles.baseName("sightings")),
                              preview: SharePreview("BLE Scanner sightings (CSV)")) {
                        Label("Export all sightings (CSV)", systemImage: "tablecells")
                    }
                    Button { importing = true } label: { Label("Import backup…", systemImage: "square.and.arrow.down") }
                } header: {
                    Text("Export and backup")
                } footer: {
                    Text("The JSON export holds everything and can be imported back. Profiles that already exist are skipped, so importing twice is safe.")
                }

                Section {
                    Button("Delete unstarred profiles with nothing saved") { confirmCleanup = true }
                    Button("Delete everything", role: .destructive) {
                        Task {
                            journalCount = (try? await app.persistence.experimentCount()) ?? 0
                            confirmDeleteAll = true
                        }
                    }
                } header: {
                    Text("Clean up")
                } footer: {
                    Text("In a crowd, phones walking past still leave many short-lived profiles (they're hidden on the Profiles tab and removed after a day). The first button clears those, and neighbours' devices, in one go.")
                }

                Section("Hardware addresses") {
                    Text("Route A (looking inside broadcasts and read values) is on each device's page.")
                    Text("Route C (importing the iPhone's own Bluetooth capture) waits on a feasibility test; see docs/route-c-spike.md in the project.")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)

                Section("Privacy") {
                    Text("Everything stays on this iPhone: no accounts, no cloud, no analytics. Scans pick up neighbours' devices too; you can delete any profile, or everything, at any time.")
                        .font(.callout)
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                    LabeledContent("Company names", value: "\(BluetoothNames.bundled.companies.count)")
                    LabeledContent("Vendor prefixes", value: "\(OUILookup.bundled.count)")
                    if app.usesFakeScanner { Text("Using pretend devices (Simulator).").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Settings")
            .task(id: app.dataVersion) {
                while !Task.isCancelled {
                    stats = try? await app.persistence.storageStats()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                Task { await importBackup(result) }
            }
            .confirmationDialog("Delete unstarred profiles?", isPresented: $confirmCleanup, titleVisibility: .visible) {
                Button("Delete them", role: .destructive) {
                    Task {
                        do {
                            let count = try await app.persistence.deleteUnstarredWithoutOwnerData()
                            app.dataChanged()
                            message = "Deleted \(count) profiles."
                        } catch { message = error.localizedDescription }
                    }
                }
            } message: {
                Text("Deletes every profile that isn't starred and has no nickname, notes, category, GATT read, saved log, address, merge, pin, journal entry or snapshot. This can't be undone.")
            }
            .confirmationDialog("Delete everything?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete all data", role: .destructive) {
                    Task { message = await app.perform { try await $0.deleteEverything() } ?? "All data deleted." }
                }
            } message: {
                Text("Every profile, sighting, note and saved read is deleted\(journalCount > 0 ? ", including \(journalCount) experiment journal entr\(journalCount == 1 ? "y" : "ies")" : ""). Export first if you might want it back.")
            }
            .alert("Done", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) {
            } message: { Text(message ?? "") }
        }
    }

    private func importBackup(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let document = try BackupDocument.decode(try Data(contentsOf: url))
            let outcome = try await app.persistence.importBackup(document)
            app.dataChanged()
            message = "Imported \(outcome.profilesAdded) profiles and \(outcome.sightingsAdded) sightings. Skipped \(outcome.profilesSkipped) that already existed."
        } catch {
            message = "Import failed: \(error.localizedDescription)"
        }
    }
}
