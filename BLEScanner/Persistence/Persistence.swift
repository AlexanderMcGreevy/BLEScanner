import BLECore
import Foundation
import SwiftData

/// The one place that reads and writes the database, on its own background
/// actor. It also runs the profile resolver (which peripheral ID belongs to
/// which profile), so two profiles can never be created for one new ID.
@ModelActor
actor Persistence {
    /// Peripheral ID → profile ID, so most sightings skip a database lookup.
    var profileIDByPeripheral: [UUID: UUID] = [:]
    var profilesByID: [UUID: DeviceProfile] = [:]
    var knownPayloads: Set<String> = []

    /// Creates the actor off the main thread, so its database work runs in
    /// the background (a model actor created on the main thread can end up
    /// doing its work there).
    static func make(inMemory: Bool = false) async throws -> Persistence {
        let container = try ModelContainer.bleScanner(inMemory: inMemory)
        return await Task.detached { Persistence(modelContainer: container) }.value
    }

    /// Call after anything that deletes or moves profiles.
    func invalidateCaches() {
        profileIDByPeripheral.removeAll()
        profilesByID.removeAll()
        knownPayloads.removeAll()
    }

    // MARK: Recording

    /// Stores a batch of sightings in one transaction. Every device gets a
    /// profile automatically the first time it is stored, unless the recorder
    /// recognised it as a device that changed its address (`linkedFrom`): then
    /// the new ID joins the old ID's profile.
    @discardableResult
    func record(_ batch: [PendingSighting], location: GeoFix?) throws -> [UUID: ProfileBadge] {
        var touched: [UUID: DeviceProfile] = [:]
        for item in batch {
            let fingerprint = Fingerprint(snapshot: item.advertisement, peripheralName: item.peripheralName)
            let profile = try resolveProfile(peripheralID: item.peripheralID, linkedFrom: item.linkedFrom,
                                             fingerprint: fingerprint, seenAt: item.timestamp)
            let hash = item.advertisement.payloadHash
            try storePayloadIfNeeded(hash: hash, snapshot: item.advertisement, at: item.timestamp)

            // The phone's position stands in for the device's (BLE range is short).
            let fix = location.flatMap { abs($0.timestamp.timeIntervalSince(item.timestamp)) < 120 ? $0 : nil }
            modelContext.insert(Sighting(profileID: profile.id, peripheralID: item.peripheralID, timestamp: item.timestamp,
                                         rssi: item.rssi, payloadHash: hash, latitude: fix?.latitude,
                                         longitude: fix?.longitude, horizontalAccuracy: fix?.horizontalAccuracy))
            profile.sightingCount += 1
            profile.lastSeen = max(profile.lastSeen, item.timestamp)
            profile.firstSeen = min(profile.firstSeen, item.timestamp)
            let updated = profile.fingerprint.updated(with: fingerprint)
            if updated != profile.fingerprint {
                profile.fingerprint = updated
            }
            // Apple broadcasts say more per packet (AirPods, Find My items) than the fingerprint keeps.
            let isApple = AppleContinuity.messages(in: item.advertisement.manufacturerData) != nil
            let guess = isApple ? CategoryGuesser.guess(item.advertisement, peripheralName: updated.name) : CategoryGuesser.guess(updated)
            if guess.rawValue != profile.categoryGuessRaw {
                profile.categoryGuessRaw = guess.rawValue
            }
            touched[item.peripheralID] = profile
        }
        try modelContext.save()
        return touched.mapValues(Self.badge)
    }

    /// The profile for a peripheral ID, creating one (and its ID record) if this is a new device.
    private func resolveProfile(peripheralID: UUID, linkedFrom: UUID?, fingerprint: Fingerprint, seenAt: Date) throws -> DeviceProfile {
        if let profileID = profileIDByPeripheral[peripheralID], let profile = try fetchProfile(profileID) {
            return profile
        }
        var descriptor = FetchDescriptor<PeripheralIDRecord>(predicate: #Predicate { $0.peripheralID == peripheralID })
        descriptor.fetchLimit = 1
        let record = try modelContext.fetch(descriptor).first
        if let record, let profile = try fetchProfile(record.profileID) {
            profileIDByPeripheral[peripheralID] = profile.id
            return profile
        }
        let profile: DeviceProfile
        if let linkedFrom, let previousID = try profileID(forPeripheral: linkedFrom), let previous = try fetchProfile(previousID),
           !previous.isPinned {
            // Same device, new address. Never automatically for a "My device"
            // profile, though: that would make a guessed ID writable.
            profile = previous
        } else {
            profile = DeviceProfile(fingerprint: fingerprint, seenAt: seenAt)
            modelContext.insert(profile)
        }
        if let record {
            record.profileID = profile.id   // an orphaned ID record: re-home it
        } else {
            modelContext.insert(PeripheralIDRecord(peripheralID: peripheralID, profileID: profile.id, firstSeen: seenAt))
        }
        profileIDByPeripheral[peripheralID] = profile.id
        profilesByID[profile.id] = profile
        return profile
    }

    func fetchProfile(_ id: UUID) throws -> DeviceProfile? {
        if let cached = profilesByID[id], !cached.isDeleted { return cached }
        var descriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        let profile = try modelContext.fetch(descriptor).first
        profilesByID[id] = profile
        return profile
    }

    private func storePayloadIfNeeded(hash: String, snapshot: AdvertisementSnapshot, at date: Date) throws {
        guard !knownPayloads.contains(hash) else { return }
        let existing = try modelContext.fetchCount(FetchDescriptor<Payload>(predicate: #Predicate { $0.payloadHash == hash }))
        if existing == 0 {
            modelContext.insert(Payload(payloadHash: hash, snapshotData: try JSONEncoder().encode(snapshot), createdAt: date))
        }
        knownPayloads.insert(hash)
    }

    static func badge(_ profile: DeviceProfile) -> ProfileBadge {
        ProfileBadge(profileID: profile.id, nickname: profile.nickname, isStarred: profile.isStarred, isPinned: profile.isPinned,
                     category: profile.categoryOverride ?? profile.categoryGuess,
                     categoryIsGuess: profile.categoryOverride == nil, firstSeen: profile.firstSeen)
    }

    // MARK: Scan sessions

    func beginScanSession(at date: Date) throws -> UUID {
        let session = ScanSession(start: date)
        modelContext.insert(session)
        try modelContext.save()
        return session.id
    }

    /// Moves the session's end forward. Called every few seconds while scanning.
    func touchScanSession(_ id: UUID, at date: Date) throws {
        var descriptor = FetchDescriptor<ScanSession>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let session = try modelContext.fetch(descriptor).first else { return }
        session.end = max(session.end, date)
        try modelContext.save()
    }

    func scanSessions(since: Date) throws -> [DateInterval] {
        let sessions = try modelContext.fetch(FetchDescriptor<ScanSession>(
            predicate: #Predicate { $0.end >= since }, sortBy: [SortDescriptor(\.start)]))
        return sessions.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
    }

    // MARK: Reading

    func badges(for peripheralIDs: [UUID]) throws -> [UUID: ProfileBadge] {
        let records = try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>(
            predicate: #Predicate { peripheralIDs.contains($0.peripheralID) }))
        var result: [UUID: ProfileBadge] = [:]
        for record in records {
            if let profile = try fetchProfile(record.profileID) { result[record.peripheralID] = Self.badge(profile) }
        }
        return result
    }

    func profileID(forPeripheral peripheralID: UUID) throws -> UUID? {
        if let cached = profileIDByPeripheral[peripheralID] { return cached }
        var descriptor = FetchDescriptor<PeripheralIDRecord>(predicate: #Predicate { $0.peripheralID == peripheralID })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.profileID
    }

    func profileSummaries() throws -> [ProfileSummary] {
        let profiles = try modelContext.fetch(FetchDescriptor<DeviceProfile>(sortBy: [SortDescriptor(\.lastSeen, order: .reverse)]))
        let records = try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>())
        let idsByProfile = Dictionary(grouping: records, by: \.profileID).mapValues { $0.map(\.peripheralID) }
        return profiles.map { summary($0, peripheralIDs: idsByProfile[$0.id] ?? []) }
    }

    func summary(_ profile: DeviceProfile, peripheralIDs: [UUID]) -> ProfileSummary {
        let fingerprint = profile.fingerprint
        return ProfileSummary(
            id: profile.id, nickname: profile.nickname, name: fingerprint.name,
            category: profile.categoryOverride ?? profile.categoryGuess, categoryIsGuess: profile.categoryOverride == nil,
            isStarred: profile.isStarred, firstSeen: profile.firstSeen, lastSeen: profile.lastSeen,
            sightingCount: profile.sightingCount, companyID: fingerprint.companyID, peripheralIDs: peripheralIDs,
            hasOwnerEdits: profile.nickname != nil || !profile.notes.isEmpty || profile.categoryOverrideRaw != nil
                || profile.gattSnapshotData != nil || profile.isPinned,
            isPinned: profile.isPinned)
    }

    func peripheralIDs(of profileID: UUID) throws -> [UUID] {
        try peripheralIDInfos(of: profileID).map(\.id)
    }

    func peripheralIDInfos(of profileID: UUID) throws -> [PeripheralIDInfo] {
        try modelContext.fetch(FetchDescriptor<PeripheralIDRecord>(predicate: #Predicate { $0.profileID == profileID }))
            .sorted { $0.firstSeen < $1.firstSeen }.map { PeripheralIDInfo(id: $0.peripheralID, firstSeen: $0.firstSeen) }
    }

    func detail(_ profileID: UUID) throws -> ProfileDetail? {
        guard let profile = try fetchProfile(profileID) else { return nil }
        let addresses = try modelContext.fetch(FetchDescriptor<AddressRecord>(
            predicate: #Predicate { $0.profileID == profileID }, sortBy: [SortDescriptor(\.recordedAt)])).map(Self.backupAddress)
        let logs = try modelContext.fetch(FetchDescriptor<SavedLog>(
            predicate: #Predicate { $0.profileID == profileID }, sortBy: [SortDescriptor(\.savedAt, order: .reverse)])).map(Self.backupLog)
        let merges = try modelContext.fetch(FetchDescriptor<MergeRecord>(
            predicate: #Predicate { $0.survivorID == profileID }, sortBy: [SortDescriptor(\.mergedAt, order: .reverse)]))
            .compactMap { record -> MergeHistoryItem? in
                guard let decoded = try? JSONDecoder().decode(BackupMergeRecord.self, from: record.recordData) else { return nil }
                let absorbed = decoded.absorbed
                return MergeHistoryItem(id: record.id, mergedAt: record.mergedAt,
                                        absorbedLabel: DisplayName.make(nickname: absorbed.core.nickname, name: absorbed.fingerprint.name,
                                                                        companyID: absorbed.fingerprint.companyID))
            }
        let suggestions = try mergeSuggestions().filter { $0.suggestion.keep == profileID || $0.suggestion.absorb == profileID }
        let idInfos = try peripheralIDInfos(of: profileID)
        return ProfileDetail(summary: summary(profile, peripheralIDs: idInfos.map(\.id)), peripheralIDInfos: idInfos, core: profile.core,
                             categoryGuess: profile.categoryGuess, fingerprint: profile.fingerprint, addresses: addresses,
                             savedLogs: logs, merges: merges, suggestions: suggestions)
    }

    func history(_ profileID: UUID, now: Date = Date(), days: Int = 7) throws -> ProfileHistory {
        let since = now.addingTimeInterval(-Double(days) * 24 * 3600)
        var descriptor = FetchDescriptor<Sighting>(
            predicate: #Predicate { $0.profileID == profileID && $0.timestamp >= since },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = 100_000
        let sightings = Array(try modelContext.fetch(descriptor).reversed())

        let dayAgo = now.addingTimeInterval(-24 * 3600)
        let lastDay = sightings.filter { $0.timestamp >= dayAgo }
        let step = max(1, lastDay.count / 2000)   // keep the chart to ~2000 points
        let rssiPoints = stride(from: 0, to: lastDay.count, by: step).map { RSSIPoint(time: lastDay[$0].timestamp, rssi: lastDay[$0].rssi) }

        let located = sightings.compactMap { s -> LocatedSighting? in
            guard let latitude = s.latitude, let longitude = s.longitude else { return nil }
            return LocatedSighting(time: s.timestamp, rssi: s.rssi, latitude: latitude, longitude: longitude,
                                   horizontalAccuracy: s.horizontalAccuracy)
        }

        // Payloads of the most recent sightings, for the highlighter and the address finder.
        let recent = sightings.suffix(60)
        let hashes = Array(Set(recent.map(\.payloadHash)))
        let payloads = try modelContext.fetch(FetchDescriptor<Payload>(predicate: #Predicate { hashes.contains($0.payloadHash) }))
        let decoder = JSONDecoder()
        let snapshotByHash = Dictionary(uniqueKeysWithValues: payloads.compactMap { payload in
            (try? decoder.decode(AdvertisementSnapshot.self, from: payload.snapshotData)).map { (payload.payloadHash, $0) }
        })
        let recentSnapshots = recent.compactMap { snapshotByHash[$0.payloadHash] }
        var distinct: [AdvertisementSnapshot] = []
        for snapshot in recentSnapshots where distinct.last != snapshot { distinct.append(snapshot) }

        return ProfileHistory(
            recentAdvertisements: distinct, recentSightingAdvertisements: recentSnapshots, rssiPoints: rssiPoints,
            strongest: located.max { $0.rssi < $1.rssi }, located: Array(located.suffix(200)),
            presenceTimes: sightings.map(\.timestamp), scanSessions: try scanSessions(since: since),
            storedSightings: sightings.count)
    }

    func mergeSuggestions() throws -> [MergeSuggestionInfo] {
        let profiles = try modelContext.fetch(FetchDescriptor<DeviceProfile>())
        let addresses = try modelContext.fetch(FetchDescriptor<AddressRecord>())
        let stableByProfile = Dictionary(grouping: addresses.filter { !(AddressType(rawValue: $0.typeRaw)?.rotates ?? false) },
                                         by: \.profileID).mapValues { $0.map(\.address) }
        var labels: [UUID: String] = [:]
        let pinned = Set(profiles.filter(\.isPinned).map(\.id))
        let candidates = profiles.map { profile -> MergeCandidate in
            let fingerprint = profile.fingerprint
            labels[profile.id] = DisplayName.make(nickname: profile.nickname, name: fingerprint.name, companyID: fingerprint.companyID)
            return MergeCandidate(profileID: profile.id, fingerprint: fingerprint, firstSeen: profile.firstSeen,
                                  lastSeen: profile.lastSeen, stableAddresses: stableByProfile[profile.id] ?? [],
                                  dismissed: Set(profile.dismissedMergeIDs.compactMap(UUID.init(uuidString:))))
        }
        return MergeSuggester.suggestions(for: candidates).map {
            MergeSuggestionInfo(suggestion: $0, keepLabel: labels[$0.keep] ?? "?", absorbLabel: labels[$0.absorb] ?? "?",
                                involvesPinned: pinned.contains($0.keep) || pinned.contains($0.absorb))
        }
    }

    func storageStats() throws -> StorageStats {
        var bytes: Int64 = 0
        if let url = modelContainer.configurations.first?.url {
            for suffix in ["", "-wal", "-shm"] {
                let path = url.path + suffix
                if let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber { bytes += size.int64Value }
            }
        }
        return StorageStats(profiles: try modelContext.fetchCount(FetchDescriptor<DeviceProfile>()),
                            sightings: try modelContext.fetchCount(FetchDescriptor<Sighting>()),
                            payloads: try modelContext.fetchCount(FetchDescriptor<Payload>()),
                            bytesOnDisk: bytes)
    }

    // MARK: Conversions

    static func backupAddress(_ record: AddressRecord) -> BackupAddress {
        BackupAddress(id: record.id, address: record.address, type: AddressType(rawValue: record.typeRaw) ?? .unknown,
                      source: AddressSource(rawValue: record.sourceRaw) ?? .foundInBroadcast,
                      confidence: AddressConfidence(rawValue: record.confidenceRaw) ?? .possible,
                      recordedAt: record.recordedAt, detail: record.detail)
    }

    static func backupLog(_ log: SavedLog) -> BackupSavedLog {
        BackupSavedLog(id: log.id, serviceUUID: log.serviceUUID, characteristicUUID: log.characteristicUUID, savedAt: log.savedAt,
                       entries: (try? JSONDecoder().decode([LogEntry].self, from: log.entriesData)) ?? [])
    }
}

extension DeviceProfile {
    var dismissedMergeIDs: [String] {
        get { (try? JSONDecoder().decode([String].self, from: dismissedMergeIDsData)) ?? [] }
        set { dismissedMergeIDsData = (try? JSONEncoder().encode(newValue)) ?? dismissedMergeIDsData }
    }

    var dismissedAddresses: [String] {
        get { (try? JSONDecoder().decode([String].self, from: dismissedAddressesData)) ?? [] }
        set { dismissedAddressesData = (try? JSONEncoder().encode(newValue)) ?? dismissedAddressesData }
    }

    var fingerprint: Fingerprint {
        get { (try? JSONDecoder().decode(Fingerprint.self, from: fingerprintData)) ?? Fingerprint() }
        set { fingerprintData = (try? JSONEncoder().encode(newValue)) ?? fingerprintData }
    }

    var categoryGuess: DeviceCategory { DeviceCategory(rawValue: categoryGuessRaw) ?? .unknown }

    var categoryOverride: DeviceCategory? {
        get { categoryOverrideRaw.flatMap(DeviceCategory.init(rawValue:)) }
        set { categoryOverrideRaw = newValue?.rawValue }
    }

    var gattSnapshot: GATTSnapshot? {
        get { gattSnapshotData.flatMap { try? JSONDecoder().decode(GATTSnapshot.self, from: $0) } }
        set { gattSnapshotData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    var knownCommands: [KnownCommand] {
        get { knownCommandsData.flatMap { try? JSONDecoder().decode([KnownCommand].self, from: $0) } ?? [] }
        set { knownCommandsData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
    }

    /// The owner-entered fields, as the value type merges and backups use.
    var core: ProfileCore {
        get {
            ProfileCore(nickname: nickname, notes: notes, categoryOverride: categoryOverride, isStarred: isStarred,
                        gattSnapshot: gattSnapshot, dismissedMergeIDs: dismissedMergeIDs.compactMap(UUID.init(uuidString:)),
                        dismissedAddresses: dismissedAddresses, isPinned: isPinned, knownCommands: knownCommands)
        }
        set {
            nickname = newValue.nickname
            notes = newValue.notes
            categoryOverride = newValue.categoryOverride
            isStarred = newValue.isStarred
            gattSnapshot = newValue.gattSnapshot
            dismissedMergeIDs = newValue.dismissedMergeIDs.map(\.uuidString)
            dismissedAddresses = newValue.dismissedAddresses
            isPinned = newValue.isPinned
            knownCommands = newValue.knownCommands
        }
    }
}
