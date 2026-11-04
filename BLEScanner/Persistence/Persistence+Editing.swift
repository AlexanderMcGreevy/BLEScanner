import BLECore
import Foundation
import SwiftData

enum PersistenceError: LocalizedError {
    case profileNotFound
    case mergeRecordNotFound
    case profileAlreadyExists

    var errorDescription: String? {
        switch self {
        case .profileNotFound: "That profile no longer exists."
        case .mergeRecordNotFound: "That merge can no longer be undone."
        case .profileAlreadyExists: "A profile with that ID already exists, so the merge can't be undone."
        }
    }
}

extension Persistence {
    // MARK: Owner edits

    func update(_ profileID: UUID, _ change: (DeviceProfile) -> Void) throws {
        guard let profile = try fetchProfile(profileID) else { throw PersistenceError.profileNotFound }
        change(profile)
        try modelContext.save()
    }

    func setNickname(_ nickname: String?, for profileID: UUID) throws {
        let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        try update(profileID) { $0.nickname = (trimmed?.isEmpty ?? true) ? nil : trimmed }
    }

    func setNotes(_ notes: String, for profileID: UUID) throws {
        try update(profileID) { $0.notes = notes }
    }

    func setStarred(_ starred: Bool, for profileID: UUID) throws {
        try update(profileID) { $0.isStarred = starred }
    }

    func setCategoryOverride(_ category: DeviceCategory?, for profileID: UUID) throws {
        try update(profileID) { $0.categoryOverride = category }
    }

    /// "These are not the same device": stop suggesting this pair.
    func dismissMerge(_ a: UUID, _ b: UUID) throws {
        try update(a) { if !$0.dismissedMergeIDs.contains(b.uuidString) { $0.dismissedMergeIDs.append(b.uuidString) } }
        try update(b) { if !$0.dismissedMergeIDs.contains(a.uuidString) { $0.dismissedMergeIDs.append(a.uuidString) } }
    }

    func saveGATTSnapshot(_ snapshot: GATTSnapshot, for profileID: UUID) throws {
        try update(profileID) { $0.gattSnapshot = snapshot }
    }

    func saveLog(_ log: BackupSavedLog, for profileID: UUID) throws {
        modelContext.insert(SavedLog(id: log.id, profileID: profileID, serviceUUID: log.serviceUUID,
                                     characteristicUUID: log.characteristicUUID, savedAt: log.savedAt,
                                     entriesData: try JSONEncoder().encode(log.entries)))
        try modelContext.save()
    }

    func deleteSavedLog(_ id: UUID) throws {
        try modelContext.delete(model: SavedLog.self, where: #Predicate { $0.id == id })
        try modelContext.save()
    }

    func acceptAddress(_ address: BackupAddress, for profileID: UUID) throws {
        let text = address.address
        let existing = try modelContext.fetchCount(FetchDescriptor<AddressRecord>(
            predicate: #Predicate { $0.profileID == profileID && $0.address == text }))
        guard existing == 0 else { return }
        modelContext.insert(AddressRecord(id: address.id, profileID: profileID, address: address.address, type: address.type,
                                          source: address.source, confidence: address.confidence,
                                          recordedAt: address.recordedAt, detail: address.detail))
        try modelContext.save()
    }

    func deleteAddress(_ id: UUID) throws {
        try modelContext.delete(model: AddressRecord.self, where: #Predicate { $0.id == id })
        try modelContext.save()
    }

    func dismissAddressCandidate(_ display: String, for profileID: UUID) throws {
        try update(profileID) { if !$0.dismissedAddresses.contains(display) { $0.dismissedAddresses.append(display) } }
    }

    // MARK: Merge and undo

    /// Folds `absorbID` into `keepID`. Records everything needed to undo it.
    /// Only ever called because the owner tapped Merge.
    /// - Parameter keepPinned: the owner's answer when one side is "My device".
    ///   Without an answer the result is pinned only if both were.
    @discardableResult
    func merge(keep keepID: UUID, absorb absorbID: UUID, at date: Date = Date(), keepPinned: Bool? = nil) throws -> UUID {
        guard keepID != absorbID, let survivor = try fetchProfile(keepID), let absorbed = try fetchProfile(absorbID) else {
            throw PersistenceError.profileNotFound
        }
        let absorbedFingerprint = absorbed.fingerprint
        let absorbedLabel = DisplayName.make(nickname: absorbed.nickname, name: absorbedFingerprint.name,
                                             companyID: absorbedFingerprint.companyID)
        let before = survivor.core
        var after = ProfileCore.merged(survivor: before, absorbed: absorbed.core, absorbedLabel: absorbedLabel)
        if let keepPinned, before.isPinned || absorbed.isPinned { after.isPinned = keepPinned }
        let survivorFingerprintBefore = survivor.fingerprint

        // Move the absorbed profile's children over, remembering exactly which.
        let idRecords = try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>(predicate: #Predicate { $0.profileID == absorbID }))
        let addresses = try modelContext.fetch(FetchDescriptor<AddressRecord>(predicate: #Predicate { $0.profileID == absorbID }))
        let logs = try modelContext.fetch(FetchDescriptor<SavedLog>(predicate: #Predicate { $0.profileID == absorbID }))
        let sightings = try modelContext.fetch(FetchDescriptor<Sighting>(predicate: #Predicate { $0.profileID == absorbID }))
        let earlierMerges = try modelContext.fetch(FetchDescriptor<MergeRecord>(predicate: #Predicate { $0.survivorID == absorbID }))
        let experiments = try modelContext.fetch(FetchDescriptor<ExperimentEntry>(predicate: #Predicate { $0.profileID == absorbID }))
        let snapshots = try modelContext.fetch(FetchDescriptor<ValueSnapshotRecord>(predicate: #Predicate { $0.profileID == absorbID }))
        let traces = try modelContext.fetch(FetchDescriptor<ReferenceTrace>(predicate: #Predicate { $0.profileID == absorbID }))
        experiments.forEach { $0.profileID = keepID }
        snapshots.forEach { $0.profileID = keepID }
        traces.forEach { $0.profileID = keepID }   // a trace goes with the surviving profile
        idRecords.forEach { $0.profileID = keepID }
        addresses.forEach { $0.profileID = keepID }
        logs.forEach { $0.profileID = keepID }
        sightings.forEach { $0.profileID = keepID }
        earlierMerges.forEach { $0.survivorID = keepID }

        let record = BackupMergeRecord(
            id: UUID(), mergedAt: date,
            absorbed: AbsorbedProfile(id: absorbID, core: absorbed.core, categoryGuess: absorbed.categoryGuess,
                                      fingerprint: absorbedFingerprint, firstSeen: absorbed.firstSeen,
                                      lastSeen: absorbed.lastSeen, sightingCount: absorbed.sightingCount),
            survivorBefore: before, survivorAfter: after, survivorFingerprintBefore: survivorFingerprintBefore,
            movedPeripheralIDs: idRecords.map(\.peripheralID), movedAddressIDs: addresses.map(\.id), movedLogIDs: logs.map(\.id))
        var fullRecord = record
        fullRecord.movedExperimentIDs = experiments.map(\.id)
        fullRecord.movedSnapshotIDs = snapshots.map(\.id)
        modelContext.insert(MergeRecord(id: record.id, survivorID: keepID, mergedAt: date,
                                        recordData: try JSONEncoder().encode(fullRecord)))

        survivor.core = after
        survivor.fingerprint = survivorFingerprintBefore.updated(with: absorbedFingerprint)
        survivor.firstSeen = min(survivor.firstSeen, absorbed.firstSeen)
        survivor.lastSeen = max(survivor.lastSeen, absorbed.lastSeen)
        survivor.sightingCount += absorbed.sightingCount
        modelContext.delete(absorbed)
        try modelContext.save()
        invalidateCaches()
        return record.id
    }

    /// Splits a merge back apart: recreates the absorbed profile with its own
    /// fields, and moves its peripheral IDs, sightings, addresses and logs back.
    func undoMerge(_ recordID: UUID) throws {
        var descriptor = FetchDescriptor<MergeRecord>(predicate: #Predicate { $0.id == recordID })
        descriptor.fetchLimit = 1
        guard let stored = try modelContext.fetch(descriptor).first else { throw PersistenceError.mergeRecordNotFound }
        let record = try JSONDecoder().decode(BackupMergeRecord.self, from: stored.recordData)
        let survivorID = stored.survivorID
        guard let survivor = try fetchProfile(survivorID) else { throw PersistenceError.profileNotFound }
        guard try fetchProfile(record.absorbed.id) == nil else { throw PersistenceError.profileAlreadyExists }

        let absorbedID = record.absorbed.id
        let restored = DeviceProfile(id: absorbedID, fingerprint: record.absorbed.fingerprint, seenAt: record.absorbed.firstSeen)
        restored.core = record.absorbed.core
        restored.categoryGuessRaw = record.absorbed.categoryGuess.rawValue
        restored.lastSeen = record.absorbed.lastSeen
        modelContext.insert(restored)

        let movedPeripheralIDs = record.movedPeripheralIDs
        let movedAddressIDs = record.movedAddressIDs
        let movedLogIDs = record.movedLogIDs
        try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>(
            predicate: #Predicate { $0.profileID == survivorID && movedPeripheralIDs.contains($0.peripheralID) }))
            .forEach { $0.profileID = absorbedID }
        try modelContext.fetch(FetchDescriptor<AddressRecord>(
            predicate: #Predicate { $0.profileID == survivorID && movedAddressIDs.contains($0.id) }))
            .forEach { $0.profileID = absorbedID }
        try modelContext.fetch(FetchDescriptor<SavedLog>(
            predicate: #Predicate { $0.profileID == survivorID && movedLogIDs.contains($0.id) }))
            .forEach { $0.profileID = absorbedID }
        let movedExperimentIDs = record.movedExperimentIDs ?? []
        let movedSnapshotIDs = record.movedSnapshotIDs ?? []
        try modelContext.fetch(FetchDescriptor<ExperimentEntry>(
            predicate: #Predicate { $0.profileID == survivorID && movedExperimentIDs.contains($0.id) }))
            .forEach { $0.profileID = absorbedID }
        try modelContext.fetch(FetchDescriptor<ValueSnapshotRecord>(
            predicate: #Predicate { $0.profileID == survivorID && movedSnapshotIDs.contains($0.id) }))
            .forEach { $0.profileID = absorbedID }
        // Every sighting remembers its peripheral ID, which is what makes this split possible.
        let movedSightings = try modelContext.fetch(FetchDescriptor<Sighting>(
            predicate: #Predicate { $0.profileID == survivorID && movedPeripheralIDs.contains($0.peripheralID) }))
        movedSightings.forEach { $0.profileID = absorbedID }

        let newSinceMerge = movedSightings.filter { $0.timestamp > record.mergedAt }
        restored.sightingCount = record.absorbed.sightingCount + newSinceMerge.count
        if let latest = newSinceMerge.map(\.timestamp).max() { restored.lastSeen = max(restored.lastSeen, latest) }

        survivor.core = survivor.core.undoingMerge(before: record.survivorBefore, after: record.survivorAfter)
        survivor.fingerprint = record.survivorFingerprintBefore
        survivor.sightingCount = max(0, survivor.sightingCount - restored.sightingCount)
        modelContext.delete(stored)
        // Save before re-reading first/last seen: fetches only see saved changes.
        try modelContext.save()
        if let first = try firstSightingTime(of: survivorID, ascending: true) { survivor.firstSeen = first }
        if let last = try firstSightingTime(of: survivorID, ascending: false) { survivor.lastSeen = last }
        try modelContext.save()
        invalidateCaches()
    }

    /// "Not the same device": moves these peripheral IDs, with their sightings,
    /// out of their profile into a new one. Used when an automatic address-change
    /// link was wrong (by the owner, or by the recorder when the old ID speaks again).
    /// Owner data (nickname, notes, addresses, logs) stays with the original profile.
    /// Returns the new profile's ID, or nil when there was nothing to move.
    @discardableResult
    func splitOff(_ peripheralIDs: [UUID], at date: Date = Date()) throws -> UUID? {
        let records = try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>(
            predicate: #Predicate { peripheralIDs.contains($0.peripheralID) }))
        guard let sourceID = records.min(by: { $0.firstSeen < $1.firstSeen })?.profileID,
              let source = try fetchProfile(sourceID) else { return nil }
        let moving = records.filter { $0.profileID == sourceID }
        // Never empty a profile: at least one ID has to stay behind.
        let total = try modelContext.fetchCount(FetchDescriptor<PeripheralIDRecord>(predicate: #Predicate { $0.profileID == sourceID }))
        guard !moving.isEmpty, moving.count < total else { return nil }

        let movingIDs = moving.map(\.peripheralID)
        let sightings = try modelContext.fetch(FetchDescriptor<Sighting>(
            predicate: #Predicate { $0.profileID == sourceID && movingIDs.contains($0.peripheralID) }))
        let firstSeen = sightings.map(\.timestamp).min() ?? moving.map(\.firstSeen).min() ?? date
        let split = DeviceProfile(fingerprint: source.fingerprint, seenAt: firstSeen)
        split.categoryGuessRaw = source.categoryGuessRaw
        split.lastSeen = sightings.map(\.timestamp).max() ?? firstSeen
        split.sightingCount = sightings.count
        split.dismissedMergeIDs = [sourceID.uuidString]
        modelContext.insert(split)
        moving.forEach { $0.profileID = split.id }
        sightings.forEach { $0.profileID = split.id }
        source.sightingCount = max(0, source.sightingCount - sightings.count)
        if !source.dismissedMergeIDs.contains(split.id.uuidString) { source.dismissedMergeIDs.append(split.id.uuidString) }

        try modelContext.save()
        if let first = try firstSightingTime(of: sourceID, ascending: true) { source.firstSeen = first }
        if let last = try firstSightingTime(of: sourceID, ascending: false) { source.lastSeen = last }
        try modelContext.save()
        invalidateCaches()
        return split.id
    }

    private func firstSightingTime(of profileID: UUID, ascending: Bool) throws -> Date? {
        var descriptor = FetchDescriptor<Sighting>(predicate: #Predicate { $0.profileID == profileID },
                                                   sortBy: [SortDescriptor(\.timestamp, order: ascending ? .forward : .reverse)])
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.timestamp
    }

    // MARK: Deleting

    /// Deletes a profile and everything under it.
    func deleteProfile(_ profileID: UUID) throws {
        try deleteProfileRows(profileID)
        try modelContext.save()
        try deleteUnreferencedPayloads()
        invalidateCaches()
    }

    private func deleteProfileRows(_ profileID: UUID) throws {
        try modelContext.delete(model: Sighting.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: PeripheralIDRecord.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: AddressRecord.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: SavedLog.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: MergeRecord.self, where: #Predicate { $0.survivorID == profileID })
        try modelContext.delete(model: ExperimentEntry.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: ValueSnapshotRecord.self, where: #Predicate { $0.profileID == profileID })
        let traceIDs = try modelContext.fetch(FetchDescriptor<ReferenceTrace>(predicate: #Predicate { $0.profileID == profileID })).map(\.id)
        try modelContext.delete(model: TraceStep.self, where: #Predicate { traceIDs.contains($0.traceID) })
        try modelContext.delete(model: ReferenceTrace.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: DeviceProfile.self, where: #Predicate { $0.id == profileID })
    }

    /// Deletes every profile, sighting and session.
    func deleteEverything() throws {
        for model in SchemaV2.models { try modelContext.delete(model: model) }
        try modelContext.save()
        invalidateCaches()
    }

    /// True when the profile holds something the owner entered or the app read from it.
    func hasOwnerData(_ profile: DeviceProfile) throws -> Bool {
        if profile.core.hasOwnerData { return true }
        let id = profile.id
        return try modelContext.fetchCount(FetchDescriptor<AddressRecord>(predicate: #Predicate { $0.profileID == id })) > 0
            || modelContext.fetchCount(FetchDescriptor<SavedLog>(predicate: #Predicate { $0.profileID == id })) > 0
            || modelContext.fetchCount(FetchDescriptor<MergeRecord>(predicate: #Predicate { $0.survivorID == id })) > 0
            || modelContext.fetchCount(FetchDescriptor<ExperimentEntry>(predicate: #Predicate { $0.profileID == id })) > 0
            || modelContext.fetchCount(FetchDescriptor<ValueSnapshotRecord>(predicate: #Predicate { $0.profileID == id })) > 0
    }

    /// The bulk clean-up for rotating-address junk: deletes every unstarred
    /// profile with nothing the owner entered. Returns how many were deleted.
    func deleteUnstarredWithoutOwnerData() throws -> Int {
        let candidates = try modelContext.fetch(FetchDescriptor<DeviceProfile>(predicate: #Predicate { !$0.isStarred }))
        var deleted = 0
        for profile in candidates where try !hasOwnerData(profile) {
            try deleteProfileRows(profile.id)
            deleted += 1
        }
        try modelContext.save()
        try deleteUnreferencedPayloads()
        invalidateCaches()
        return deleted
    }

    // MARK: Maintenance

    struct MaintenanceResult: Sendable, Equatable {
        var sightingsDeleted: Int
        var profilesPruned: Int
        var payloadsDeleted: Int
    }

    /// Applies the retention rules. Run at launch and hourly.
    @discardableResult
    func runMaintenance(now: Date = Date(), policy: RetentionPolicy = RetentionPolicy()) throws -> MaintenanceResult {
        // 1. Old sightings of unstarred profiles go, however many there are,
        //    so an always-in-range neighbour can't build a long location history.
        let starred = try modelContext.fetch(FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.isStarred })).map(\.id)
        let cutoff = policy.sightingCutoff(now: now)
        let oldUnstarred = #Predicate<Sighting> { $0.timestamp < cutoff && !starred.contains($0.profileID) }
        let sightingsDeleted = try modelContext.fetchCount(FetchDescriptor(predicate: oldUnstarred))
        if sightingsDeleted > 0 { try modelContext.delete(model: Sighting.self, where: oldUnstarred) }

        // 2. Profiles seen only briefly, long ago, with nothing worth keeping.
        let briefCount = policy.briefSightingCount
        let staleBefore = now.addingTimeInterval(-policy.briefProfileAge)
        let brief = try modelContext.fetch(FetchDescriptor<DeviceProfile>(predicate: #Predicate {
            !$0.isStarred && $0.sightingCount < briefCount && $0.lastSeen < staleBefore
        }))
        var pruned = 0
        for profile in brief {
            let facts = RetentionPolicy.ProfileFacts(isStarred: profile.isStarred, sightingCount: profile.sightingCount,
                                                     lastSeen: profile.lastSeen, hasOwnerData: try hasOwnerData(profile))
            guard policy.shouldPrune(facts, now: now) else { continue }
            try deleteProfileRows(profile.id)
            pruned += 1
        }
        try modelContext.save()

        // 3. Payloads no sighting refers to any more.
        let payloadsDeleted = (sightingsDeleted > 0 || pruned > 0) ? try deleteUnreferencedPayloads() : 0
        if pruned > 0 { invalidateCaches() }
        return MaintenanceResult(sightingsDeleted: sightingsDeleted, profilesPruned: pruned, payloadsDeleted: payloadsDeleted)
    }

    /// Payloads are only deleted when no sighting refers to them, so no sighting
    /// can ever lose its payload.
    @discardableResult
    func deleteUnreferencedPayloads() throws -> Int {
        var descriptor = FetchDescriptor<Sighting>()
        descriptor.propertiesToFetch = [\.payloadHash]
        let inUse = Set(try modelContext.fetch(descriptor).map(\.payloadHash))
        let payloads = try modelContext.fetch(FetchDescriptor<Payload>())
        var deleted = 0
        for payload in payloads where !inUse.contains(payload.payloadHash) {
            modelContext.delete(payload)
            deleted += 1
        }
        try modelContext.save()
        knownPayloads.removeAll()
        return deleted
    }
}
