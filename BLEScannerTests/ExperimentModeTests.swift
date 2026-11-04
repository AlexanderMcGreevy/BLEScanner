import BLECore
import Foundation
import SwiftData
import Testing
@testable import BLEScanner

/// Experiment mode against the pretend washer (`FakeScanner`), an in-memory store and the real gate.
@MainActor @Suite struct ExperimentModeTests {
    static let washer = FakeScanner.sampleDevices.first { $0.peripheralName == "WSH-2041" }!
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// An app with the washer's profile stored and (optionally) pinned, connected to the fake washer.
    func makeApp(pinned: Bool = true, modeOn: Bool = true) async throws -> (AppModel, GATTModel, UUID) {
        let persistence = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let app = AppModel(scanner: FakeScanner(devices: [Self.washer]), persistence: persistence, usesFakeScanner: true)
        let id = Self.washer.id
        try await persistence.record([PendingSighting(peripheralID: id, peripheralName: "WSH-2041", timestamp: t0, rssi: -55,
                                                      advertisement: Self.washer.advertisement(0))], location: nil)
        let profileID = try #require(try await persistence.profileID(forPeripheral: id))
        if pinned { try await persistence.setPinned(true, for: profileID) }
        if modeOn { app.enableExperimentMode() }
        let model = GATTModel(profileID: profileID, peripheralID: id)
        await model.connect(app: app)
        #expect(model.isConnected)
        return (app, model, profileID)
    }

    var commandRef: CharacteristicRef {
        CharacteristicRef(serviceUUID: "7E570000-0000-4000-8000-00000000AAAA", characteristicUUID: "7E570002-0000-4000-8000-00000000AAAA")
    }

    func request(_ model: GATTModel, _ bytes: [UInt8] = [0x01], id: String = "s1.c1", type: WriteType = .withResponse) -> WriteRequest {
        WriteRequest(peripheralID: model.peripheralID, target: model.refs[id]!, characteristicID: id, bytes: Data(bytes), writeType: type)
    }

    func received(_ model: GATTModel) -> [WriteRequest] {
        (model.activeSession as! FakeGATTSession).state.withLock { $0.received }
    }

    // MARK: E2: the gate, at the point of writing, with the fake device

    @Test func confirmedWriteReachesTheDeviceAndIsJournaled() async throws {
        let (app, model, profileID) = try await makeApp()
        let r = request(model)
        let token = app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true)
        let (result, record) = await model.runExperiment(r, token: token, app: app, autoSnapshot: true)
        guard case .sent(let confirmed, let assessment, _) = result else { Issue.record("Expected sent, got \(result)"); return }
        #expect(confirmed)
        #expect(assessment.level == .neverSeen)
        #expect(received(model) == [r])
        let entry = try #require(record)
        #expect(entry.before == nil && entry.after == nil)   // the command characteristic can't be read back
        // The reaction shows in the status characteristic, in the snapshot taken after.
        let afterID = try #require(entry.afterSnapshotID)
        #expect(entry.beforeSnapshotID != nil)
        let after = try #require(try await app.persistence.snapshot(afterID))
        let status = after.values.first { $0.target.characteristicUUID.hasPrefix("7E570001") }?.data
        #expect(status?[2] == 0x01)                          // the pretend washer "started"
        #expect(status?[3] == 0x01)                          // and echoes the last command
        let journal = try await app.persistence.experiments(profileID: profileID)
        #expect(journal.map(\.id) == [entry.id])
        #expect(try await app.persistence.snapshots(profileID: profileID).count == 2)
    }

    @Test func refusedWhenExperimentModeOff() async throws {
        let (app, model, profileID) = try await makeApp(modeOn: false)
        let r = request(model)
        let (result, record) = await model.runExperiment(r, token: app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true),
                                                         app: app, autoSnapshot: false)
        #expect(result.refusal == .experimentModeOff)
        #expect(record == nil && received(model).isEmpty)
        #expect(try await app.persistence.experimentCount(profileID: profileID) == 0)
    }

    @Test func refusedWhenNotPinned() async throws {
        let (app, model, _) = try await makeApp(pinned: false)
        let r = request(model)
        let result = await app.writer.write(r, token: app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true),
                                            on: model.activeSession!)
        #expect(result.refusal == .notPinned)
        #expect(received(model).isEmpty)
    }

    @Test func refusedOnFirmwareChannelUnlessAllowed() async throws {
        let (app, model, _) = try await makeApp()
        let r = request(model, id: "s2.c0")
        let blocked = await app.writer.write(r, token: app.writer.mintToken(for: r, shownLevel: .blocked, acknowledged: true),
                                             on: model.activeSession!)
        #expect(blocked.refusal == .firmwareBlocked("Nordic Secure DFU"))
        app.setFirmwareWritesAllowed(true)
        let allowed = await app.writer.write(r, token: app.writer.mintToken(for: r, shownLevel: .blocked, acknowledged: true),
                                             on: model.activeSession!)
        #expect(allowed.refusal == nil)
        #expect(received(model).count == 1)
    }

    @Test func refusedWithoutToken() async throws {
        let (app, model, _) = try await makeApp()
        let result = await app.writer.write(request(model), token: nil, on: model.activeSession!)
        #expect(result.refusal == .noToken)
        #expect(received(model).isEmpty)
    }

    @Test func refusedWithoutTickForUnknownOrSuspiciousWrites() async throws {
        let (app, model, profileID) = try await makeApp()
        let unknown = request(model)
        let r1 = await app.writer.write(unknown, token: app.writer.mintToken(for: unknown, shownLevel: .neverSeen, acknowledged: false),
                                        on: model.activeSession!)
        #expect(r1.refusal == .needsAcknowledgement(.neverSeen))
        // The pretend washer calls s1.c2 "Factory reset": suspicious even though it's a known command.
        let reset = request(model, [0x00], id: "s1.c2")
        try await app.persistence.addKnownCommand(KnownCommand(target: reset.target, bytes: reset.bytes), to: profileID)
        let assessment = await app.writer.assess(reset, on: model.activeSession!)
        #expect(assessment?.level == .suspicious)
        #expect(assessment?.reassurance.isEmpty == false)
        let r2 = await app.writer.write(reset, token: app.writer.mintToken(for: reset, shownLevel: .suspicious, acknowledged: false),
                                        on: model.activeSession!)
        #expect(r2.refusal == .needsAcknowledgement(.suspicious))
        #expect(received(model).isEmpty)
    }

    @Test func tokenIsSingleUseAndBoundToItsRequest() async throws {
        let (app, model, _) = try await makeApp()
        let r = request(model)
        let token = app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true)
        let other = await app.writer.write(request(model, [0x02]), token: token, on: model.activeSession!)
        #expect(other.refusal == .tokenDoesNotMatch)
        let fresh = app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect(await app.writer.write(r, token: fresh, on: model.activeSession!).refusal == nil)
        #expect(await app.writer.write(r, token: fresh, on: model.activeSession!).refusal == .tokenAlreadyUsed)
        #expect(received(model).count == 1)
    }

    @Test func knownCommandMakesItSeenExactly() async throws {
        let (app, model, profileID) = try await makeApp()
        let r = request(model)
        try await app.persistence.addKnownCommand(KnownCommand(target: r.target, bytes: r.bytes, note: "Start"), to: profileID)
        #expect(await app.writer.assess(r, on: model.activeSession!)?.level == .seenExactly)
        // No tick needed for a write the device's own app is known to send.
        let result = await app.writer.write(r, token: app.writer.mintToken(for: r, shownLevel: .seenExactly, acknowledged: false),
                                            on: model.activeSession!)
        #expect(result.refusal == nil)
        #expect(await app.writer.assess(request(model, [0x07]), on: model.activeSession!)?.level == .newValue)
    }

    @Test func deviceErrorIsJournaledWithItsMeaning() async throws {
        let (app, model, profileID) = try await makeApp()
        (model.activeSession as! FakeGATTSession).state.withLock { $0.failNextWrite = ("CBATTErrorDomain", 3) }
        let r = request(model)
        let (result, record) = await model.runExperiment(r, token: app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true),
                                                         app: app, autoSnapshot: false)
        guard case .failed(let failure, _, _) = result else { Issue.record("Expected a failure"); return }
        #expect(failure.domain == "CBATTErrorDomain" && failure.code == 3)
        #expect(record?.outcome.title == "Write not permitted")
        #expect(try await app.persistence.experimentCount(profileID: profileID) == 1)
    }

    @Test func experimentModeNeverSurvivesTheBackground() async throws {
        let (app, _, _) = try await makeApp()
        app.setFirmwareWritesAllowed(true)
        app.scenePhaseChanged(.background)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!app.experimentModeOn && !app.firmwareWritesAllowed)
        app.setFirmwareWritesAllowed(true)   // can't be switched on while experiment mode is off
        #expect(!app.firmwareWritesAllowed)
    }

    // MARK: E3: snapshots and the button-press test

    @Test func snapshotsShowWhatChanged() async throws {
        let (app, model, _) = try await makeApp(pinned: false, modeOn: false)   // reading needs neither
        let before = try #require(await model.takeSnapshot(.beforeButton, app: app))
        // The pretend washer's door byte flips every 15 s; script it directly instead of waiting.
        (model.activeSession as! FakeGATTSession).state.withLock {
            $0.values["s1.c2"] = Data([0x42])
        }
        let after = try #require(await model.takeSnapshot(.afterButton, app: app))
        let changes = SnapshotComparison.compare(before, after).filter { $0.target.characteristicUUID.hasPrefix("7E570003") }
        #expect(changes.count == 1)
        #expect(changes.first?.changedIndices == [0])
        #expect(before.values.count == 4)   // every readable characteristic
    }

    // MARK: E1: pin and merges

    @Test func mergeWithPinnedDefaultsToUnpinnedAndUndoRestoresThePin() async throws {
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let a = UUID(), b = UUID()
        func sighting(_ id: UUID, _ time: Date) -> PendingSighting {
            PendingSighting(peripheralID: id, peripheralName: nil, timestamp: time, rssi: -60,
                            advertisement: AdvertisementSnapshot(localName: "WSH-2041", serviceUUIDs: ["7E57"]))
        }
        try await store.record([sighting(a, t0)], location: nil)
        try await store.record([sighting(b, t0 + 3600)], location: nil)
        let pinnedID = try #require(try await store.profileID(forPeripheral: a))
        let otherID = try #require(try await store.profileID(forPeripheral: b))
        try await store.setPinned(true, for: pinnedID)
        #expect(try await store.mergeSuggestions().first?.involvesPinned == true)

        let recordID = try await store.merge(keep: pinnedID, absorb: otherID)
        #expect(try await store.isPinned(pinnedID) == false)
        #expect(try await store.pinnedPeripheralIDs().isEmpty)
        try await store.undoMerge(recordID)
        #expect(try await store.isPinned(pinnedID))
        #expect(try await store.pinnedPeripheralIDs() == [a])

        _ = try await store.merge(keep: pinnedID, absorb: otherID, keepPinned: true)
        #expect(try await store.pinnedPeripheralIDs() == [a, b])
    }

    @Test func addressChangesNeverJoinAPinnedProfileAutomatically() async throws {
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let a = UUID(), b = UUID()
        try await store.record([PendingSighting(peripheralID: a, peripheralName: nil, timestamp: t0, rssi: -60,
                                                advertisement: AdvertisementSnapshot(localName: "Washer"))], location: nil)
        let profileID = try #require(try await store.profileID(forPeripheral: a))
        try await store.setPinned(true, for: profileID)
        try await store.record([PendingSighting(peripheralID: b, peripheralName: nil, timestamp: t0 + 10, rssi: -60,
                                                advertisement: AdvertisementSnapshot(localName: "Washer"), linkedFrom: a)], location: nil)
        #expect(try await store.profileID(forPeripheral: b) != profileID)
        #expect(try await store.pinnedPeripheralIDs() == [a])
    }

    @Test func pinJournalAndSnapshotsProtectFromPruning() async throws {
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let a = UUID()
        try await store.record([PendingSighting(peripheralID: a, peripheralName: nil, timestamp: t0, rssi: -60,
                                                advertisement: AdvertisementSnapshot(localName: "Washer"))], location: nil)
        let profileID = try #require(try await store.profileID(forPeripheral: a))
        try await store.setPinned(true, for: profileID)
        let result = try await store.runMaintenance(now: t0 + 30 * 24 * 3600)
        #expect(result.profilesPruned == 0)
        #expect(try await store.profileSummaries().count == 1)
    }

    // MARK: E4: backup round trip and migration

    @Test func journalAndSnapshotsSurviveExportAndImport() async throws {
        let (app, model, profileID) = try await makeApp()
        let r = request(model)
        _ = await model.runExperiment(r, token: app.writer.mintToken(for: r, shownLevel: .neverSeen, acknowledged: true),
                                      app: app, autoSnapshot: true)
        let entryID = try #require(try await app.persistence.experiments(profileID: profileID).first?.id)
        try await app.persistence.annotateExperiment(entryID, tags: [.screenChanged], note: "Display blinked")
        try await app.persistence.addKnownCommand(KnownCommand(target: r.target, bytes: Data([0xA0]), note: "Wake"), to: profileID)
        let document = try await app.persistence.makeBackup()
        let decoded = try BackupDocument.decode(try document.encoded())
        #expect(decoded.schemaVersion == 2)

        let target = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        _ = try await target.importBackup(decoded)
        let journal = try await target.experiments(profileID: profileID)
        #expect(journal.count == 1)
        #expect(journal.first?.record.note == "Display blinked")
        #expect(journal.first?.record.tags == [.screenChanged])
        #expect(try await target.snapshots(profileID: profileID).count == 2)
        #expect(try await target.isPinned(profileID))
        #expect(try await target.gateFacts(forPeripheral: Self.washer.id).known.commands.first?.note == "Wake")
    }

    @Test func schemaOneBackupStillImports() async throws {
        let profileID = UUID(), peripheral = UUID()
        let json = """
        {"schemaVersion":1,"app":"BLEScanner","exportedAt":"2027-01-15T08:00:00.000Z","payloads":{},"scanSessions":[],
         "profiles":[{"id":"\(profileID)","core":{"notes":"old","isStarred":false,"dismissedMergeIDs":[],"dismissedAddresses":[]},
          "categoryGuess":"Unknown","fingerprint":{"serviceUUIDs":[],"serviceDataKeys":[]},"firstSeen":"2027-01-15T08:00:00.000Z",
          "lastSeen":"2027-01-15T08:00:00.000Z","sightingCount":0,"peripheralIDs":["\(peripheral)"],"addresses":[],"savedLogs":[],
          "mergeRecords":[],"sightings":[]}]}
        """
        let document = try BackupDocument.decode(Data(json.utf8))
        let store = Persistence(modelContainer: try ModelContainer.bleScanner(inMemory: true))
        let result = try await store.importBackup(document)
        #expect(result.profilesAdded == 1)
        #expect(try await store.experimentCount(profileID: profileID) == 0)
        #expect(try await store.isPinned(profileID) == false)
    }

    /// Opens a store written with schema V1, migrates it to V2 and checks nothing changed.
    @Test func versionOneStoreMigratesUntouched() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("old.store")
        let profileID = UUID(), peripheral = UUID()

        do {
            let v1 = try ModelContainer(for: Schema(versionedSchema: SchemaV1.self), configurations: ModelConfiguration(url: url))
            let context = ModelContext(v1)
            let profile = SchemaV1.DeviceProfile(id: profileID, fingerprint: Fingerprint(name: "Washer"), seenAt: t0)
            profile.nickname = "Old washer"
            profile.isStarred = true
            profile.sightingCount = 3
            context.insert(profile)
            context.insert(SchemaV1.PeripheralIDRecord(peripheralID: peripheral, profileID: profileID, firstSeen: t0))
            for i in 0..<3 {
                context.insert(SchemaV1.Sighting(profileID: profileID, peripheralID: peripheral, timestamp: t0 + Double(i), rssi: -60 - i,
                                                 payloadHash: "abc"))
            }
            try context.save()
        }

        let v2 = try ModelContainer.bleScanner(url: url)
        let context = ModelContext(v2)
        let profiles = try context.fetch(FetchDescriptor<DeviceProfile>())
        #expect(profiles.count == 1)
        let profile = try #require(profiles.first)
        #expect(profile.id == profileID && profile.nickname == "Old washer" && profile.isStarred && profile.sightingCount == 3)
        #expect(profile.fingerprint.name == "Washer")
        #expect(!profile.isPinned && profile.knownCommands.isEmpty)
        #expect(try context.fetch(FetchDescriptor<Sighting>()).map(\.rssi).sorted() == [-62, -61, -60])
        #expect(try context.fetch(FetchDescriptor<PeripheralIDRecord>()).first?.peripheralID == peripheral)
        #expect(try context.fetchCount(FetchDescriptor<ExperimentEntry>()) == 0)
    }
}

extension WriteResult {
    var refusal: WriteRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
}

