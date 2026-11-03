import BLECore
import Foundation
import SwiftData
import Testing
@testable import BLEScanner

/// Recorder, resolver and store tests, against an in-memory database.
@Suite struct PersistenceTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeStore() throws -> (ModelContainer, Persistence) {
        let container = try ModelContainer.bleScanner(inMemory: true)
        return (container, Persistence(modelContainer: container))
    }

    func sighting(_ peripheral: UUID, _ time: Date, name: String = "Govee_H5075_9C1A", byte: UInt8 = 1,
                  rssi: Int = -60) -> PendingSighting {
        PendingSighting(peripheralID: peripheral, peripheralName: nil, timestamp: time, rssi: rssi,
                        advertisement: AdvertisementSnapshot(localName: name, manufacturerData: Data([0x88, 0xEC, 0x00, byte]),
                                                             serviceUUIDs: ["EC88"]))
    }

    func address(_ text: String, at time: Date) -> BackupAddress {
        BackupAddress(id: UUID(), address: text, type: .public, source: .foundInBroadcast, confidence: .likely,
                      recordedAt: time, detail: "Manufacturer data, bytes 2–7")
    }

    // MARK: Stage 2

    @Test func everyDeviceGetsAProfileThatSurvivesRelaunch() async throws {
        let (container, store) = try makeStore()
        let a = UUID(), b = UUID()
        try await store.record([sighting(a, t0), sighting(b, t0, name: "Other")], location: nil)
        try await store.record([sighting(a, t0 + 120)], location: nil)
        #expect(try await store.profileSummaries().count == 2)

        // "Quit and relaunch": a fresh actor on the same store finds the same profile.
        let relaunched = Persistence(modelContainer: container)
        let badges = try await relaunched.record([sighting(a, t0 + 240)], location: nil)
        let summaries = try await relaunched.profileSummaries()
        #expect(summaries.count == 2)
        let profileA = try #require(summaries.first { $0.peripheralIDs == [a] })
        #expect(profileA.sightingCount == 3)
        #expect(profileA.firstSeen == t0)
        #expect(profileA.lastSeen == t0 + 240)
        #expect(badges[a]?.profileID == profileA.id)
    }

    @Test func sightingsCarryLocationWhenAvailable() async throws {
        let (_, store) = try makeStore()
        let a = UUID()
        let fix = GeoFix(latitude: 42.34, longitude: -71.09, horizontalAccuracy: 65, timestamp: t0)
        try await store.record([sighting(a, t0, rssi: -50)], location: fix)
        try await store.record([sighting(a, t0 + 600, rssi: -80)], location: nil)   // location denied
        let profileID = try #require(try await store.profileID(forPeripheral: a))
        let history = try await store.history(profileID, now: t0 + 700)
        #expect(history.located.count == 1)
        #expect(history.strongest?.latitude == 42.34)
        #expect(history.storedSightings == 2)
    }

    @Test func changedIDProducesMergeSuggestion() async throws {
        let (_, store) = try makeStore()
        let oldID = UUID(), newID = UUID()
        try await store.record([sighting(oldID, t0), sighting(oldID, t0 + 100)], location: nil)
        // iOS hands the same thermometer a new ID an hour later.
        try await store.record([sighting(newID, t0 + 3600)], location: nil)
        let suggestions = try await store.mergeSuggestions()
        #expect(suggestions.count == 1)
        let keep = try await store.profileID(forPeripheral: oldID)
        #expect(suggestions.first?.suggestion.keep == keep)

        // "Not the same device" makes it go away for good.
        let absorb = try #require(try await store.profileID(forPeripheral: newID))
        try await store.dismissMerge(try #require(keep), absorb)
        #expect(try await store.mergeSuggestions().isEmpty)
    }

    /// The main protection against data loss: merge two profiles that have
    /// notes and addresses, undo it, and check nothing is lost.
    @Test func mergeThenUndoLosesNothing() async throws {
        let (_, store) = try makeStore()
        let a = UUID(), b = UUID()
        try await store.record([sighting(a, t0), sighting(a, t0 + 60, byte: 2)], location: nil)
        try await store.record([sighting(b, t0 + 1000, byte: 3), sighting(b, t0 + 1060), sighting(b, t0 + 1120)], location: nil)
        let keepID = try #require(try await store.profileID(forPeripheral: a))
        let absorbID = try #require(try await store.profileID(forPeripheral: b))

        try await store.setNotes("Bytes 3-5 are the temperature", for: keepID)
        try await store.setNickname("Kitchen thermometer", for: keepID)
        try await store.setNotes("Showed up after a Bluetooth reset", for: absorbID)
        try await store.setStarred(true, for: absorbID)
        try await store.setCategoryOverride(.sensor, for: absorbID)
        try await store.acceptAddress(address("A4:C1:38:00:00:01", at: t0), for: keepID)
        try await store.acceptAddress(address("A4:C1:38:00:00:02", at: t0 + 1), for: absorbID)
        try await store.saveLog(BackupSavedLog(id: UUID(), serviceUUID: "180F", characteristicUUID: "2A19", savedAt: t0 + 2,
                                               entries: [LogEntry(timestamp: t0 + 2, value: Data([0x5F]))]), for: absorbID)
        try await store.saveGATTSnapshot(GATTSnapshot(capturedAt: t0 + 3, services: []), for: absorbID)

        let keepBefore = try await store.makeBackup(profileID: keepID, now: t0)
        let absorbBefore = try await store.makeBackup(profileID: absorbID, now: t0)

        let recordID = try await store.merge(keep: keepID, absorb: absorbID, at: t0 + 5000)
        let merged = try #require(try await store.detail(keepID))
        #expect(try await store.profileSummaries().count == 1)
        #expect(merged.core.notes.contains("Bytes 3-5 are the temperature"))
        #expect(merged.core.notes.contains("Showed up after a Bluetooth reset"))
        #expect(merged.core.isStarred)
        #expect(merged.addresses.count == 2)
        #expect(merged.savedLogs.count == 1)
        #expect(merged.summary.peripheralIDs.count == 2)
        #expect(merged.summary.sightingCount == 5)
        #expect(merged.merges.count == 1)
        // New sightings under the absorbed ID now land on the survivor.
        let badges = try await store.record([sighting(b, t0 + 6000)], location: nil)
        #expect(badges[b]?.profileID == keepID)

        try await store.undoMerge(recordID)
        #expect(try await store.profileSummaries().count == 2)
        let keepAfter = try await store.makeBackup(profileID: keepID, now: t0)
        let absorbAfter = try await store.makeBackup(profileID: absorbID, now: t0)
        #expect(keepAfter.profiles == keepBefore.profiles)

        // The absorbed profile is back with everything, plus the one sighting it got while merged.
        var absorbAfterProfile = try #require(absorbAfter.profiles.first)
        let absorbBeforeProfile = try #require(absorbBefore.profiles.first)
        #expect(absorbAfterProfile.sightings.count == absorbBeforeProfile.sightings.count + 1)
        #expect(absorbAfterProfile.sightingCount == absorbBeforeProfile.sightingCount + 1)
        #expect(absorbAfterProfile.lastSeen == t0 + 6000)
        absorbAfterProfile.sightings.removeLast()
        absorbAfterProfile.sightingCount -= 1
        absorbAfterProfile.lastSeen = absorbBeforeProfile.lastSeen
        #expect(absorbAfterProfile == absorbBeforeProfile)
    }

    // MARK: Retention

    @Test func retentionDeletesOldUnstarredSightingsButNeverOwnerData() async throws {
        let (_, store) = try makeStore()
        let now = t0 + 10 * 24 * 3600
        let busy = UUID(), brief = UUID(), starred = UUID(), nicknamed = UUID(), recent = UUID()
        try await store.record((0..<6).map { sighting(busy, t0 + Double($0) * 120, name: "Busy") }, location: nil)
        try await store.record([sighting(brief, t0, name: "Brief"), sighting(brief, t0 + 120, name: "Brief")], location: nil)
        try await store.record([sighting(starred, t0, name: "Starred"), sighting(starred, t0 + 120, name: "Starred")], location: nil)
        try await store.record([sighting(nicknamed, t0, name: "Nick"), sighting(nicknamed, t0 + 120, name: "Nick")], location: nil)
        try await store.record([sighting(recent, now - 3600, name: "Recent")], location: nil)
        try await store.setStarred(true, for: try #require(try await store.profileID(forPeripheral: starred)))
        try await store.setNickname("My lamp", for: try #require(try await store.profileID(forPeripheral: nicknamed)))

        let result = try await store.runMaintenance(now: now)
        #expect(result.profilesPruned == 1)
        #expect(result.sightingsDeleted == 6 + 2 + 2)   // every old unstarred sighting: busy, brief and nicknamed

        let names = Set(try await store.profileSummaries().compactMap(\.name))
        #expect(names == ["Busy", "Starred", "Nick", "Recent"])
        let backup = try await store.makeBackup(now: now)
        let sightingsByName = Dictionary(uniqueKeysWithValues: backup.profiles.map { ($0.fingerprint.name!, $0.sightings.count) })
        #expect(sightingsByName == ["Busy": 0, "Starred": 2, "Nick": 0, "Recent": 1])
        // Payloads no sighting refers to are gone; the rest are kept.
        let stats = try await store.storageStats()
        #expect(stats.payloads == 2)
    }

    @Test func scanSessionsAreRecorded() async throws {
        let (_, store) = try makeStore()
        let id = try await store.beginScanSession(at: t0)
        try await store.touchScanSession(id, at: t0 + 30)
        try await store.touchScanSession(id, at: t0 + 10)   // never moves backwards
        #expect(try await store.scanSessions(since: t0 - 1) == [DateInterval(start: t0, end: t0 + 30)])
    }

    @Test func deletingAProfileDeletesEverythingUnderIt() async throws {
        let (_, store) = try makeStore()
        let a = UUID(), b = UUID()
        try await store.record([sighting(a, t0), sighting(b, t0, name: "Keep me", byte: 9)], location: nil)
        let profileID = try #require(try await store.profileID(forPeripheral: a))
        try await store.acceptAddress(address("A4:C1:38:00:00:01", at: t0), for: profileID)
        try await store.deleteProfile(profileID)
        let stats = try await store.storageStats()
        #expect(stats.profiles == 1)
        #expect(stats.sightings == 1)
        #expect(stats.payloads == 1)
        #expect(try await store.profileID(forPeripheral: a) == nil)

        try await store.deleteEverything()
        #expect(try await store.storageStats().profiles == 0)
    }

    // MARK: Stage 8

    /// A JSON export imported into an empty store reproduces the same profiles and sightings.
    @Test func exportImportRoundTrip() async throws {
        let (_, source) = try makeStore()
        let a = UUID(), b = UUID(), c = UUID()
        let fix = GeoFix(latitude: 42.3398, longitude: -71.0892, horizontalAccuracy: 65, timestamp: t0)
        try await source.record([sighting(a, t0), sighting(b, t0 + 1, name: "Speaker", byte: 7)], location: fix)
        try await source.record([sighting(c, t0 + 7200, name: "Speaker", byte: 7)], location: nil)
        let profileA = try #require(try await source.profileID(forPeripheral: a))
        let profileB = try #require(try await source.profileID(forPeripheral: b))
        let profileC = try #require(try await source.profileID(forPeripheral: c))
        try await source.setNotes("Line one, \"quoted\"\nLine two", for: profileA)
        try await source.acceptAddress(address("A4:C1:38:00:00:01", at: t0), for: profileA)
        try await source.saveLog(BackupSavedLog(id: UUID(), serviceUUID: "180F", characteristicUUID: "2A19", savedAt: t0,
                                                entries: [LogEntry(timestamp: t0, value: Data([1, 2]))]), for: profileA)
        try await source.saveGATTSnapshot(GATTSnapshot(capturedAt: t0, services: [
            GATTServiceInfo(id: "s0", uuid: "180F", isPrimary: true, characteristics: [
                GATTCharacteristicInfo(id: "s0.c0", uuid: "2A19", properties: [.read, .notify], lastValue: Data([0x5F]), lastValueAt: t0),
            ]),
        ]), for: profileB)
        try await source.merge(keep: profileB, absorb: profileC, at: t0 + 8000)
        let session = try await source.beginScanSession(at: t0)
        try await source.touchScanSession(session, at: t0 + 7300)

        let exported = try await source.makeBackup(now: t0)
        let decoded = try BackupDocument.decode(try exported.encoded())

        let (_, target) = try makeStore()
        let result = try await target.importBackup(decoded)
        #expect(result.profilesAdded == 2)
        #expect(result.sightingsAdded == 3)
        #expect(try await target.makeBackup(now: t0) == exported)

        // Importing again is harmless.
        let again = try await target.importBackup(decoded)
        #expect(again.profilesAdded == 0)
        #expect(again.profilesSkipped == 2)

        // And the merge made before export can still be undone after import.
        let recordID = try #require(exported.profiles.first { $0.id == profileB }?.mergeRecords.first?.id)
        try await target.undoMerge(recordID)
        #expect(try await target.profileSummaries().count == 3)
    }

    /// A wrong automatic link can be split off again, losing nothing.
    @Test func linkedAddressCanBeSplitOff() async throws {
        let (_, store) = try makeStore()
        let oldID = UUID(), newID = UUID()
        try await store.record([sighting(oldID, t0), sighting(oldID, t0 + 120)], location: nil)
        var linked = sighting(newID, t0 + 200)
        linked.linkedFrom = oldID
        try await store.record([linked, sighting(newID, t0 + 320)], location: nil)
        let profileID = try #require(try await store.profileID(forPeripheral: oldID))
        try await store.setNickname("Kitchen", for: profileID)
        #expect(try await store.profileID(forPeripheral: newID) == profileID)
        #expect(try await store.profileSummaries().count == 1)

        let splitID = try #require(try await store.splitOff([newID]))
        let summaries = try await store.profileSummaries()
        #expect(summaries.count == 2)
        let original = try #require(summaries.first { $0.id == profileID })
        let split = try #require(summaries.first { $0.id == splitID })
        #expect(original.peripheralIDs == [oldID])
        #expect(original.sightingCount == 2)
        #expect(original.lastSeen == t0 + 120)
        #expect(original.nickname == "Kitchen")   // owner data stays
        #expect(split.peripheralIDs == [newID])
        #expect(split.sightingCount == 2)
        #expect(split.firstSeen == t0 + 200)
        #expect(try await store.mergeSuggestions().isEmpty)   // and they're not suggested again
        // The last ID can't be split off a profile.
        #expect(try await store.splitOff([oldID]) == nil)
    }
}

@Suite struct RecorderTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// The throttle stores the expected number of rows for a scripted burst of packets.
    @MainActor @Test func burstOfPacketsIsThrottled() async throws {
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let recorder = SightingRecorder(persistence: store, live: LiveDeviceStore(), location: nil)
        let device = UUID()
        // 10 minutes at 10 packets per second, same payload.
        for i in 0..<6000 {
            await recorder.handle(Discovery(peripheralID: device, peripheralName: nil, rssi: -60,
                                            advertisement: AdvertisementSnapshot(localName: "Burst"), timestamp: t0 + Double(i) / 10))
        }
        await recorder.flushDatabase()
        let stats = try await store.storageStats()
        #expect(stats.sightings == 5)   // t = 0, 120, 240, 360, 480 s
        #expect(stats.profiles == 1)
        #expect(stats.payloads == 1)
    }

    /// A phone that changes its address keeps one row and one profile.
    @MainActor @Test func addressChangeKeepsOneDeviceAndProfile() async throws {
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let live = LiveDeviceStore()
        let recorder = SightingRecorder(persistence: store, live: live, location: nil)
        let base = Date().addingTimeInterval(-60)
        let oldID = UUID(), newID = UUID(), neighbour = UUID()
        func phone(_ id: UUID, _ seconds: Double, rssi: Int, seed: Int) -> Discovery {
            Discovery(peripheralID: id, peripheralName: nil, rssi: rssi,
                      advertisement: AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x10, 0x05, 0x1B, 0x18,
                                                                                  UInt8(seed & 0xFF), 0x10, 0x44]),
                                                           isConnectable: false),
                      timestamp: base + seconds)
        }
        for step in 0..<40 {   // 20 s on the old address, while a second phone sits further away
            await recorder.handle(phone(oldID, Double(step) * 0.5, rssi: -60, seed: step))
            await recorder.handle(phone(neighbour, Double(step) * 0.5 + 0.1, rssi: -85, seed: step * 3))
        }
        for step in 41..<80 {  // then the first phone switches address
            await recorder.handle(phone(newID, Double(step) * 0.5, rssi: -61, seed: step))
            await recorder.handle(phone(neighbour, Double(step) * 0.5 + 0.1, rssi: -85, seed: step * 3))
        }
        await recorder.flushUI()
        await recorder.flushDatabase()

        #expect(live.devices.count == 2)
        let phoneRow = try #require(live.devices[oldID])
        #expect(phoneRow.peripheralIDs == [oldID, newID])
        #expect(phoneRow.peripheralID == newID)
        let summaries = try await store.profileSummaries()
        #expect(summaries.count == 2)
        let profile = try #require(summaries.first { $0.peripheralIDs.contains(oldID) })
        #expect(Set(profile.peripheralIDs) == [oldID, newID])
        #expect(try await store.profileID(forPeripheral: newID) == profile.id)
    }

    /// The whole pipeline, driven by the fake scanner: every device gets a profile and shows up live.
    @MainActor @Test func fakeScannerFillsListAndStore() async throws {
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let live = LiveDeviceStore()
        let recorder = SightingRecorder(persistence: store, live: live, location: nil)
        let scanner = FakeScanner(interval: .milliseconds(50))
        await recorder.start(scanner.discoveries())
        scanner.startScanning()
        try await Task.sleep(for: .seconds(2))
        scanner.stopScanning()
        await recorder.stop()

        #expect(live.devices.count == FakeScanner.sampleDevices.count)
        #expect(try await store.profileSummaries().count == FakeScanner.sampleDevices.count)
        #expect(live.devices.values.allSatisfy { $0.badge != nil })
        #expect(try await store.scanSessions(since: .distantPast).count == 1)
    }

    @Test func fakeGATTSessionReadsAndFailsLikeARealOne() async throws {
        let scanner = FakeScanner()
        let speaker = FakeScanner.sampleDevices[2]
        let session = try await scanner.connect(to: speaker.id)
        let tree = try await session.discoverAll()
        #expect(tree.map(\.uuid).contains("180F"))
        #expect(try await session.read("s1.c0") == Data([0x5F]))
        await #expect(throws: (any Error).self) { try await session.read("s2.c0") }
    }
}
