import BLECore
import Foundation
import SwiftData

/// A snapshot as the UI lists it.
struct SnapshotInfo: Sendable, Hashable, Identifiable {
    var snapshot: ValueSnapshot
    var profileID: UUID
    var id: UUID { snapshot.id }
}

/// A journal entry as the UI lists it.
struct ExperimentInfo: Sendable, Hashable, Identifiable {
    var record: ExperimentRecord
    var profileID: UUID
    var deviceLabel: String
    var id: UUID { record.id }
}

/// Experiment mode's storage: the pin, known commands, the journal and snapshots.
extension Persistence {
    // MARK: Pin and known commands

    func isPinned(_ profileID: UUID) throws -> Bool {
        try fetchProfile(profileID)?.isPinned ?? false
    }

    func setPinned(_ pinned: Bool, for profileID: UUID) throws {
        try update(profileID) { $0.isPinned = pinned }
    }

    /// Every peripheral ID that belongs to a "My device" profile.
    func pinnedPeripheralIDs() throws -> Set<UUID> {
        let pinned = try modelContext.fetch(FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.isPinned })).map(\.id)
        guard !pinned.isEmpty else { return [] }
        return Set(try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>(
            predicate: #Predicate { pinned.contains($0.profileID) })).map(\.peripheralID))
    }

    /// What the write gate needs to know about the device behind a peripheral ID.
    func gateFacts(forPeripheral peripheralID: UUID) throws -> (pinned: Set<UUID>, known: KnownCommands) {
        let known = try profileID(forPeripheral: peripheralID).flatMap { try fetchProfile($0) }?.knownCommands ?? []
        return (try pinnedPeripheralIDs(), KnownCommands(known))
    }

    func addKnownCommand(_ command: KnownCommand, to profileID: UUID) throws {
        try update(profileID) { $0.knownCommands.append(command) }
    }

    func deleteKnownCommand(_ id: UUID, from profileID: UUID) throws {
        try update(profileID) { $0.knownCommands.removeAll { $0.id == id } }
    }

    // MARK: Journal

    func saveExperiment(_ record: ExperimentRecord, profileID: UUID) throws {
        let id = record.id
        var descriptor = FetchDescriptor<ExperimentEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        let data = try JSONEncoder().encode(record)
        if let existing = try modelContext.fetch(descriptor).first {
            existing.note = record.note
            existing.recordData = data
        } else {
            modelContext.insert(ExperimentEntry(id: record.id, profileID: profileID, timestamp: record.timestamp,
                                                serviceUUID: record.target.serviceUUID,
                                                characteristicUUID: record.target.characteristicUUID,
                                                note: record.note, recordData: data))
        }
        try modelContext.save()
    }

    /// Changes the owner's tags and note on an entry.
    func annotateExperiment(_ id: UUID, tags: [ExperimentRecord.Tag], note: String) throws {
        var descriptor = FetchDescriptor<ExperimentEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let entry = try modelContext.fetch(descriptor).first,
              var record = try? JSONDecoder().decode(ExperimentRecord.self, from: entry.recordData) else { return }
        record.tags = tags
        record.note = note
        entry.note = note
        entry.recordData = try JSONEncoder().encode(record)
        try modelContext.save()
    }

    /// Newest first; for one profile, or (nil) every device.
    func experiments(profileID: UUID? = nil) throws -> [ExperimentInfo] {
        let descriptor = profileID.map { id in
            FetchDescriptor<ExperimentEntry>(predicate: #Predicate { $0.profileID == id }, sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        } ?? FetchDescriptor<ExperimentEntry>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        let decoder = JSONDecoder()
        var labels: [UUID: String] = [:]
        return try modelContext.fetch(descriptor).compactMap { entry in
            guard let record = try? decoder.decode(ExperimentRecord.self, from: entry.recordData) else { return nil }
            if labels[entry.profileID] == nil {
                let profile = try fetchProfile(entry.profileID)
                labels[entry.profileID] = profile.map {
                    DisplayName.make(nickname: $0.nickname, name: $0.fingerprint.name, companyID: $0.fingerprint.companyID)
                } ?? "Deleted device"
            }
            return ExperimentInfo(record: record, profileID: entry.profileID, deviceLabel: labels[entry.profileID]!)
        }
    }

    func experimentCount(profileID: UUID? = nil) throws -> Int {
        if let profileID {
            return try modelContext.fetchCount(FetchDescriptor<ExperimentEntry>(predicate: #Predicate { $0.profileID == profileID }))
        }
        return try modelContext.fetchCount(FetchDescriptor<ExperimentEntry>())
    }

    func deleteExperiment(_ id: UUID) throws {
        try modelContext.delete(model: ExperimentEntry.self, where: #Predicate { $0.id == id })
        try modelContext.save()
    }

    /// Deletes every journal entry (for one profile, or all).
    func deleteAllExperiments(profileID: UUID? = nil) throws {
        if let profileID {
            try modelContext.delete(model: ExperimentEntry.self, where: #Predicate { $0.profileID == profileID })
        } else {
            try modelContext.delete(model: ExperimentEntry.self)
        }
        try modelContext.save()
    }

    // MARK: Snapshots

    func saveSnapshot(_ snapshot: ValueSnapshot, profileID: UUID) throws {
        modelContext.insert(ValueSnapshotRecord(id: snapshot.id, profileID: profileID, takenAt: snapshot.takenAt,
                                                labelRaw: snapshot.label.rawValue, experimentID: snapshot.experimentID,
                                                snapshotData: try JSONEncoder().encode(snapshot)))
        try modelContext.save()
    }

    /// Newest first.
    func snapshots(profileID: UUID) throws -> [SnapshotInfo] {
        let decoder = JSONDecoder()
        return try modelContext.fetch(FetchDescriptor<ValueSnapshotRecord>(
            predicate: #Predicate { $0.profileID == profileID }, sortBy: [SortDescriptor(\.takenAt, order: .reverse)]))
            .compactMap { record in
                (try? decoder.decode(ValueSnapshot.self, from: record.snapshotData)).map { SnapshotInfo(snapshot: $0, profileID: profileID) }
            }
    }

    func snapshot(_ id: UUID) throws -> ValueSnapshot? {
        var descriptor = FetchDescriptor<ValueSnapshotRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first.flatMap { try? JSONDecoder().decode(ValueSnapshot.self, from: $0.snapshotData) }
    }

    func snapshotCount(profileID: UUID) throws -> Int {
        try modelContext.fetchCount(FetchDescriptor<ValueSnapshotRecord>(predicate: #Predicate { $0.profileID == profileID }))
    }

    func deleteSnapshot(_ id: UUID) throws {
        try modelContext.delete(model: ValueSnapshotRecord.self, where: #Predicate { $0.id == id })
        try modelContext.save()
    }
}
