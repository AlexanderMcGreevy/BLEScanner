import BLECore
import Foundation
import SwiftData

// The database, version 2: V1 plus experiment mode (the "My device" pin,
// known commands, the experiment journal, value snapshots and reference
// traces). V1's models are copied unchanged apart from two new
// DeviceProfile fields with defaults, so the migration is lightweight and
// leaves existing data as it was. Later changes go in a SchemaV3.

enum SchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)

    static var models: [any PersistentModel.Type] {
        [DeviceProfile.self, PeripheralIDRecord.self, Sighting.self, Payload.self,
         ScanSession.self, MergeRecord.self, AddressRecord.self, SavedLog.self,
         ExperimentEntry.self, ValueSnapshotRecord.self, ReferenceTrace.self, TraceStep.self]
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
        /// New in V2. "My device": experiment mode can only write to pinned profiles.
        var isPinned: Bool = false
        /// New in V2. JSON of `[KnownCommand]`, or nil for none.
        var knownCommandsData: Data? = nil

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

    // MARK: New in V2 (experiment mode)

    /// One journal entry: a write sent to a device and what happened.
    /// The full record is JSON of `ExperimentRecord`; the columns are for searching and deleting.
    @Model final class ExperimentEntry {
        #Index<ExperimentEntry>([\.profileID, \.timestamp])

        @Attribute(.unique) var id: UUID
        var profileID: UUID
        var timestamp: Date
        var serviceUUID: String
        var characteristicUUID: String
        /// The owner's note, kept as a column so the journal can be searched.
        var note: String
        var recordData: Data

        init(id: UUID, profileID: UUID, timestamp: Date, serviceUUID: String, characteristicUUID: String,
             note: String, recordData: Data) {
            self.id = id
            self.profileID = profileID
            self.timestamp = timestamp
            self.serviceUUID = serviceUUID
            self.characteristicUUID = characteristicUUID
            self.note = note
            self.recordData = recordData
        }
    }

    /// Every readable value at one moment. JSON of `ValueSnapshot`.
    @Model final class ValueSnapshotRecord {
        #Index<ValueSnapshotRecord>([\.profileID, \.takenAt])

        @Attribute(.unique) var id: UUID
        var profileID: UUID
        var takenAt: Date
        var labelRaw: String
        var experimentID: UUID?
        var snapshotData: Data

        init(id: UUID, profileID: UUID, takenAt: Date, labelRaw: String, experimentID: UUID?, snapshotData: Data) {
            self.id = id
            self.profileID = profileID
            self.takenAt = takenAt
            self.labelRaw = labelRaw
            self.experimentID = experimentID
            self.snapshotData = snapshotData
        }
    }

    /// A capture of the device's own app talking to it (Stage T). Defined now so
    /// the phone migrates once; filled in when the capture importer exists.
    @Model final class ReferenceTrace {
        @Attribute(.unique) var id: UUID
        var profileID: UUID
        var importedAt: Date
        var sourceName: String
        var note: String

        init(id: UUID = UUID(), profileID: UUID, importedAt: Date, sourceName: String, note: String = "") {
            self.id = id
            self.profileID = profileID
            self.importedAt = importedAt
            self.sourceName = sourceName
            self.note = note
        }
    }

    /// One step of a reference trace.
    @Model final class TraceStep {
        #Index<TraceStep>([\.traceID, \.index])

        var traceID: UUID
        var index: Int
        var timestamp: Date
        var connectionID: Int
        /// `TraceStepValue.Operation` raw value.
        var operationRaw: String
        /// ATT handle: the number that names a characteristic on the wire (apps never see these).
        var handle: Int
        var serviceUUID: String?
        var characteristicUUID: String?
        var instanceIndex: Int?
        var bytes: Data
        /// Index of the step that answered this one (a notification after a write).
        var answeredByIndex: Int?
        var note: String
        /// JSON of anything else the parser found, so new fields don't need a new schema.
        var extra: Data?

        init(traceID: UUID, index: Int, timestamp: Date, connectionID: Int, operationRaw: String, handle: Int,
             serviceUUID: String?, characteristicUUID: String?, instanceIndex: Int?, bytes: Data,
             answeredByIndex: Int? = nil, note: String = "", extra: Data? = nil) {
            self.traceID = traceID
            self.index = index
            self.timestamp = timestamp
            self.connectionID = connectionID
            self.operationRaw = operationRaw
            self.handle = handle
            self.serviceUUID = serviceUUID
            self.characteristicUUID = characteristicUUID
            self.instanceIndex = instanceIndex
            self.bytes = bytes
            self.answeredByIndex = answeredByIndex
            self.note = note
            self.extra = extra
        }
    }
}

typealias DeviceProfile = SchemaV2.DeviceProfile
typealias PeripheralIDRecord = SchemaV2.PeripheralIDRecord
typealias Sighting = SchemaV2.Sighting
typealias Payload = SchemaV2.Payload
typealias ScanSession = SchemaV2.ScanSession
typealias MergeRecord = SchemaV2.MergeRecord
typealias AddressRecord = SchemaV2.AddressRecord
typealias SavedLog = SchemaV2.SavedLog
typealias ExperimentEntry = SchemaV2.ExperimentEntry
typealias ValueSnapshotRecord = SchemaV2.ValueSnapshotRecord
typealias ReferenceTrace = SchemaV2.ReferenceTrace
typealias TraceStep = SchemaV2.TraceStep

enum BLEMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self] }
    static var stages: [MigrationStage] { [v1ToV2] }

    /// Only adds things (two defaulted fields, four new models), so SwiftData can do it alone.
    static let v1ToV2 = MigrationStage.lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self)
}

extension ModelContainer {
    static func bleScanner(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration("BLEScanner", isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: Schema(versionedSchema: SchemaV2.self), migrationPlan: BLEMigrationPlan.self,
                                  configurations: configuration)
    }

    /// A store at a specific file (used by the migration test).
    static func bleScanner(url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(versionedSchema: SchemaV2.self), migrationPlan: BLEMigrationPlan.self,
                           configurations: ModelConfiguration(url: url))
    }
}
