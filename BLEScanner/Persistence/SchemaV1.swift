import BLECore
import Foundation
import SwiftData

// The database, version 1. Later changes go in a SchemaV2 with a migration
// stage in `BLEMigrationPlan`, so an update never loses data.
//
// Child records point at their profile with a plain `profileID` rather than a
// SwiftData relationship. That keeps queries simple and fast (a busy device
// can have tens of thousands of sightings), makes merges a matter of changing
// one field, and lets every sighting remember which iOS peripheral ID it came
// from so a merge can always be split apart again. `Persistence` deletes the
// children when it deletes a profile.

enum SchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [DeviceProfile.self, PeripheralIDRecord.self, Sighting.self, Payload.self,
         ScanSession.self, MergeRecord.self, AddressRecord.self, SavedLog.self]
    }

    /// One physical device, as best we can tell.
    @Model final class DeviceProfile {
        @Attribute(.unique) var id: UUID
        var nickname: String?
        var notes: String
        var categoryGuessRaw: String
        var categoryOverrideRaw: String?
        var isStarred: Bool
        var firstSeen: Date
        var lastSeen: Date
        /// All-time number of stored sightings (kept even after old sightings are deleted).
        var sightingCount: Int
        /// JSON of `Fingerprint`.
        var fingerprintData: Data
        /// JSON of `GATTSnapshot`: the service tree and last values read after connecting.
        var gattSnapshotData: Data?
        /// JSON of `[String]`: profile IDs the owner said are a different device.
        /// (Stored as JSON because SwiftData's array attributes are unreliable.)
        var dismissedMergeIDsData: Data
        /// JSON of `[String]`: address candidates the owner dismissed.
        var dismissedAddressesData: Data

        init(id: UUID = UUID(), fingerprint: Fingerprint, seenAt: Date) {
            self.id = id
            notes = ""
            categoryGuessRaw = CategoryGuesser.guess(fingerprint).rawValue
            isStarred = false
            firstSeen = seenAt
            lastSeen = seenAt
            sightingCount = 0
            fingerprintData = (try? JSONEncoder().encode(fingerprint)) ?? Data()
            dismissedMergeIDsData = Data("[]".utf8)
            dismissedAddressesData = Data("[]".utf8)
        }
    }

    /// One iOS peripheral UUID, owned by exactly one profile.
    @Model final class PeripheralIDRecord {
        @Attribute(.unique) var peripheralID: UUID
        var profileID: UUID
        var firstSeen: Date

        init(peripheralID: UUID, profileID: UUID, firstSeen: Date) {
            self.peripheralID = peripheralID
            self.profileID = profileID
            self.firstSeen = firstSeen
        }
    }

    /// "This device was here, this loud, at this time (and place)."
    @Model final class Sighting {
        #Index<Sighting>([\.profileID, \.timestamp], [\.timestamp])

        var profileID: UUID
        var peripheralID: UUID
        var timestamp: Date
        var rssi: Int
        var latitude: Double?
        var longitude: Double?
        var horizontalAccuracy: Double?
        /// Points at a `Payload`.
        var payloadHash: String

        init(profileID: UUID, peripheralID: UUID, timestamp: Date, rssi: Int, payloadHash: String,
             latitude: Double? = nil, longitude: Double? = nil, horizontalAccuracy: Double? = nil) {
            self.profileID = profileID
            self.peripheralID = peripheralID
            self.timestamp = timestamp
            self.rssi = rssi
            self.payloadHash = payloadHash
            self.latitude = latitude
            self.longitude = longitude
            self.horizontalAccuracy = horizontalAccuracy
        }
    }

    /// One distinct advertisement payload, stored once and shared by every
    /// sighting that carried it. Only deleted when no sighting refers to it.
    @Model final class Payload {
        // Not called `hash`: that name belongs to NSObject underneath SwiftData.
        @Attribute(.unique) var payloadHash: String
        /// JSON of `AdvertisementSnapshot`.
        var snapshotData: Data
        var createdAt: Date

        init(payloadHash: String, snapshotData: Data, createdAt: Date) {
            self.payloadHash = payloadHash
            self.snapshotData = snapshotData
            self.createdAt = createdAt
        }
    }

    /// A period when the app was actually scanning. `end` moves forward while
    /// scanning, so after a crash it still marks the last moment we know about.
    @Model final class ScanSession {
        @Attribute(.unique) var id: UUID
        var start: Date
        var end: Date

        init(id: UUID = UUID(), start: Date) {
            self.id = id
            self.start = start
            end = start
        }
    }

    /// Everything needed to undo one merge. JSON of `BackupMergeRecord`.
    @Model final class MergeRecord {
        @Attribute(.unique) var id: UUID
        var survivorID: UUID
        var mergedAt: Date
        var recordData: Data

        init(id: UUID, survivorID: UUID, mergedAt: Date, recordData: Data) {
            self.id = id
            self.survivorID = survivorID
            self.mergedAt = mergedAt
            self.recordData = recordData
        }
    }

    /// A hardware address the owner accepted (Part 2).
    @Model final class AddressRecord {
        @Attribute(.unique) var id: UUID
        var profileID: UUID
        var address: String
        var typeRaw: String
        var sourceRaw: String
        var confidenceRaw: String
        var recordedAt: Date
        var detail: String

        init(id: UUID = UUID(), profileID: UUID, address: String, type: AddressType, source: AddressSource,
             confidence: AddressConfidence, recordedAt: Date, detail: String) {
            self.id = id
            self.profileID = profileID
            self.address = address
            typeRaw = type.rawValue
            sourceRaw = source.rawValue
            confidenceRaw = confidence.rawValue
            self.recordedAt = recordedAt
            self.detail = detail
        }
    }

    /// A live value log the owner chose to keep. Entries are JSON of `[LogEntry]`.
    @Model final class SavedLog {
        @Attribute(.unique) var id: UUID
        var profileID: UUID
        var serviceUUID: String
        var characteristicUUID: String
        var savedAt: Date
        var entriesData: Data

        init(id: UUID = UUID(), profileID: UUID, serviceUUID: String, characteristicUUID: String,
             savedAt: Date, entriesData: Data) {
            self.id = id
            self.profileID = profileID
            self.serviceUUID = serviceUUID
            self.characteristicUUID = characteristicUUID
            self.savedAt = savedAt
            self.entriesData = entriesData
        }
    }
}

typealias DeviceProfile = SchemaV1.DeviceProfile
typealias PeripheralIDRecord = SchemaV1.PeripheralIDRecord
typealias Sighting = SchemaV1.Sighting
typealias Payload = SchemaV1.Payload
typealias ScanSession = SchemaV1.ScanSession
typealias MergeRecord = SchemaV1.MergeRecord
typealias AddressRecord = SchemaV1.AddressRecord
typealias SavedLog = SchemaV1.SavedLog

enum BLEMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

extension ModelContainer {
    static func bleScanner(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration("BLEScanner", isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: Schema(versionedSchema: SchemaV1.self), migrationPlan: BLEMigrationPlan.self,
                                  configurations: configuration)
    }
}
