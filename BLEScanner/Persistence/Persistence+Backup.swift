import BLECore
import Foundation
import SwiftData

extension Persistence {
    /// Builds the full-fidelity export, for one profile or (nil) everything.
    func makeBackup(profileID: UUID? = nil, now: Date = Date()) throws -> BackupDocument {
        let profiles: [DeviceProfile]
        if let profileID {
            profiles = try fetchProfile(profileID).map { [$0] } ?? []
        } else {
            profiles = try modelContext.fetch(FetchDescriptor<DeviceProfile>(sortBy: [SortDescriptor(\.firstSeen)]))
        }
        let decoder = JSONDecoder()
        var usedHashes = Set<String>()
        var backupProfiles: [BackupProfile] = []

        for profile in profiles {
            let id = profile.id
            let sightings = try modelContext.fetch(FetchDescriptor<Sighting>(
                predicate: #Predicate { $0.profileID == id }, sortBy: [SortDescriptor(\.timestamp)]))
            usedHashes.formUnion(sightings.map(\.payloadHash))
            let merges = try modelContext.fetch(FetchDescriptor<MergeRecord>(
                predicate: #Predicate { $0.survivorID == id }, sortBy: [SortDescriptor(\.mergedAt)]))
            backupProfiles.append(BackupProfile(
                id: id, core: profile.core, categoryGuess: profile.categoryGuess, fingerprint: profile.fingerprint,
                firstSeen: profile.firstSeen, lastSeen: profile.lastSeen, sightingCount: profile.sightingCount,
                peripheralIDs: try peripheralIDs(of: id),
                addresses: try modelContext.fetch(FetchDescriptor<AddressRecord>(
                    predicate: #Predicate { $0.profileID == id }, sortBy: [SortDescriptor(\.recordedAt)])).map(Self.backupAddress),
                savedLogs: try modelContext.fetch(FetchDescriptor<SavedLog>(
                    predicate: #Predicate { $0.profileID == id }, sortBy: [SortDescriptor(\.savedAt)])).map(Self.backupLog),
                mergeRecords: merges.compactMap { try? decoder.decode(BackupMergeRecord.self, from: $0.recordData) },
                sightings: sightings.map {
                    BackupSighting(peripheralID: $0.peripheralID, timestamp: $0.timestamp, rssi: $0.rssi, latitude: $0.latitude,
                                   longitude: $0.longitude, horizontalAccuracy: $0.horizontalAccuracy, payloadHash: $0.payloadHash)
                },
                experiments: try experiments(profileID: id).map(\.record).reversed(),
                snapshots: try snapshots(profileID: id).map(\.snapshot).reversed()))
        }

        let hashes = Array(usedHashes)
        var payloads: [String: AdvertisementSnapshot] = [:]
        for payload in try modelContext.fetch(FetchDescriptor<Payload>(predicate: #Predicate { hashes.contains($0.payloadHash) })) {
            payloads[payload.payloadHash] = try? decoder.decode(AdvertisementSnapshot.self, from: payload.snapshotData)
        }
        let sessions = profileID == nil
            ? try modelContext.fetch(FetchDescriptor<ScanSession>(sortBy: [SortDescriptor(\.start)]))
                .map { BackupScanSession(id: $0.id, start: $0.start, end: $0.end) }
            : []
        return BackupDocument(exportedAt: now, profiles: backupProfiles, payloads: payloads, scanSessions: sessions)
    }

    /// Reads a backup into the store. Profiles that already exist (same ID)
    /// are skipped rather than overwritten, so importing twice is harmless.
    func importBackup(_ document: BackupDocument) throws -> ImportResult {
        let encoder = JSONEncoder()
        var result = ImportResult(profilesAdded: 0, profilesSkipped: 0, sightingsAdded: 0)

        for (hash, snapshot) in document.payloads {
            let exists = try modelContext.fetchCount(FetchDescriptor<Payload>(predicate: #Predicate { $0.payloadHash == hash })) > 0
            if !exists { modelContext.insert(Payload(payloadHash: hash, snapshotData: try encoder.encode(snapshot), createdAt: document.exportedAt)) }
        }

        for backup in document.profiles {
            if try fetchProfile(backup.id) != nil {
                result.profilesSkipped += 1
                continue
            }
            let profileID = backup.id
            let profile = DeviceProfile(id: profileID, fingerprint: backup.fingerprint, seenAt: backup.firstSeen)
            profile.core = backup.core
            profile.categoryGuessRaw = backup.categoryGuess.rawValue
            profile.lastSeen = backup.lastSeen
            profile.sightingCount = backup.sightingCount
            modelContext.insert(profile)

            for peripheralID in backup.peripheralIDs {
                // A peripheral ID can only belong to one profile; keep the existing owner.
                let taken = try modelContext.fetchCount(FetchDescriptor<PeripheralIDRecord>(
                    predicate: #Predicate { $0.peripheralID == peripheralID })) > 0
                if !taken {
                    let first = backup.sightings.first { $0.peripheralID == peripheralID }?.timestamp ?? backup.firstSeen
                    modelContext.insert(PeripheralIDRecord(peripheralID: peripheralID, profileID: profileID, firstSeen: first))
                }
            }
            for s in backup.sightings {
                modelContext.insert(Sighting(profileID: profileID, peripheralID: s.peripheralID, timestamp: s.timestamp, rssi: s.rssi,
                                             payloadHash: s.payloadHash, latitude: s.latitude, longitude: s.longitude,
                                             horizontalAccuracy: s.horizontalAccuracy))
            }
            for a in backup.addresses {
                modelContext.insert(AddressRecord(id: a.id, profileID: profileID, address: a.address, type: a.type, source: a.source,
                                                  confidence: a.confidence, recordedAt: a.recordedAt, detail: a.detail))
            }
            for log in backup.savedLogs {
                modelContext.insert(SavedLog(id: log.id, profileID: profileID, serviceUUID: log.serviceUUID,
                                             characteristicUUID: log.characteristicUUID, savedAt: log.savedAt,
                                             entriesData: try encoder.encode(log.entries)))
            }
            for merge in backup.mergeRecords {
                modelContext.insert(MergeRecord(id: merge.id, survivorID: profileID, mergedAt: merge.mergedAt,
                                                recordData: try encoder.encode(merge)))
            }
            // Schema 2: the experiment journal and snapshots (absent in schema 1 backups).
            for record in backup.experiments ?? [] {
                modelContext.insert(ExperimentEntry(id: record.id, profileID: profileID, timestamp: record.timestamp,
                                                    serviceUUID: record.target.serviceUUID,
                                                    characteristicUUID: record.target.characteristicUUID,
                                                    note: record.note, recordData: try encoder.encode(record)))
            }
            for snapshot in backup.snapshots ?? [] {
                modelContext.insert(ValueSnapshotRecord(id: snapshot.id, profileID: profileID, takenAt: snapshot.takenAt,
                                                        labelRaw: snapshot.label.rawValue, experimentID: snapshot.experimentID,
                                                        snapshotData: try encoder.encode(snapshot)))
            }
            result.profilesAdded += 1
            result.sightingsAdded += backup.sightings.count
        }

        for session in document.scanSessions {
            let id = session.id
            let exists = try modelContext.fetchCount(FetchDescriptor<ScanSession>(predicate: #Predicate { $0.id == id })) > 0
            if !exists {
                let stored = ScanSession(id: session.id, start: session.start)
                stored.end = session.end ?? session.start
                modelContext.insert(stored)
            }
        }
        try modelContext.save()
        invalidateCaches()
        return result
    }
}
