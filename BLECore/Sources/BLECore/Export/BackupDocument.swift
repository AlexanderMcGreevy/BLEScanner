import Foundation

/// The full-fidelity JSON export. It holds enough to rebuild the database,
/// and `Import backup` reads it back. Bump `currentSchemaVersion` whenever
/// the shape changes, and keep reading older versions.
public struct BackupDocument: Sendable, Hashable, Codable {
    /// 1: the base app. 2: experiment mode (pin, known commands, journal, snapshots).
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var app: String
    public var exportedAt: Date
    public var profiles: [BackupProfile]
    /// Distinct advertisement payloads, keyed by `payloadHash`. Sightings refer to these.
    public var payloads: [String: AdvertisementSnapshot]
    public var scanSessions: [BackupScanSession]

    public init(exportedAt: Date, profiles: [BackupProfile], payloads: [String: AdvertisementSnapshot],
                scanSessions: [BackupScanSession]) {
        schemaVersion = Self.currentSchemaVersion
        app = "BLEScanner"
        self.exportedAt = exportedAt
        self.profiles = profiles
        self.payloads = payloads
        self.scanSessions = scanSessions
    }

    public func encoded() throws -> Data { try BackupCoding.encoder().encode(self) }

    public static func decode(_ data: Data) throws -> BackupDocument {
        let document = try BackupCoding.decoder().decode(BackupDocument.self, from: data)
        guard document.schemaVersion <= currentSchemaVersion else {
            throw BackupError.newerSchema(document.schemaVersion)
        }
        return document
    }
}

public enum BackupError: Error, LocalizedError {
    case newerSchema(Int)
    public var errorDescription: String? {
        switch self {
        case .newerSchema(let version): "This backup was made by a newer version of the app (schema \(version))."
        }
    }
}

public struct BackupProfile: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var core: ProfileCore
    public var categoryGuess: DeviceCategory
    public var fingerprint: Fingerprint
    public var firstSeen: Date
    public var lastSeen: Date
    public var sightingCount: Int
    public var peripheralIDs: [UUID]
    public var addresses: [BackupAddress]
    public var savedLogs: [BackupSavedLog]
    public var mergeRecords: [BackupMergeRecord]
    public var sightings: [BackupSighting]
    /// Schema 2 and later; nil when reading a schema 1 backup.
    public var experiments: [ExperimentRecord]?
    public var snapshots: [ValueSnapshot]?

    public init(id: UUID, core: ProfileCore, categoryGuess: DeviceCategory, fingerprint: Fingerprint,
                firstSeen: Date, lastSeen: Date, sightingCount: Int, peripheralIDs: [UUID],
                addresses: [BackupAddress] = [], savedLogs: [BackupSavedLog] = [],
                mergeRecords: [BackupMergeRecord] = [], sightings: [BackupSighting] = [],
                experiments: [ExperimentRecord]? = nil, snapshots: [ValueSnapshot]? = nil) {
        self.experiments = experiments
        self.snapshots = snapshots
        self.id = id
        self.core = core
        self.categoryGuess = categoryGuess
        self.fingerprint = fingerprint
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.sightingCount = sightingCount
        self.peripheralIDs = peripheralIDs
        self.addresses = addresses
        self.savedLogs = savedLogs
        self.mergeRecords = mergeRecords
        self.sightings = sightings
    }
}

public struct BackupAddress: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var address: String
    public var type: AddressType
    public var source: AddressSource
    public var confidence: AddressConfidence
    public var recordedAt: Date
    /// Where it was found ("Manufacturer data bytes 4–9, reversed").
    public var detail: String

    public init(id: UUID, address: String, type: AddressType, source: AddressSource,
                confidence: AddressConfidence, recordedAt: Date, detail: String) {
        self.id = id
        self.address = address
        self.type = type
        self.source = source
        self.confidence = confidence
        self.recordedAt = recordedAt
        self.detail = detail
    }
}

public struct BackupSavedLog: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var serviceUUID: String
    public var characteristicUUID: String
    public var savedAt: Date
    public var entries: [LogEntry]

    public init(id: UUID, serviceUUID: String, characteristicUUID: String, savedAt: Date, entries: [LogEntry]) {
        self.id = id
        self.serviceUUID = serviceUUID
        self.characteristicUUID = characteristicUUID
        self.savedAt = savedAt
        self.entries = entries
    }
}

/// Everything about a profile that was folded into another, so the merge can be undone.
public struct AbsorbedProfile: Sendable, Hashable, Codable {
    public var id: UUID
    public var core: ProfileCore
    public var categoryGuess: DeviceCategory
    public var fingerprint: Fingerprint
    public var firstSeen: Date
    public var lastSeen: Date
    public var sightingCount: Int

    public init(id: UUID, core: ProfileCore, categoryGuess: DeviceCategory, fingerprint: Fingerprint,
                firstSeen: Date, lastSeen: Date, sightingCount: Int) {
        self.id = id
        self.core = core
        self.categoryGuess = categoryGuess
        self.fingerprint = fingerprint
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.sightingCount = sightingCount
    }
}

public struct BackupMergeRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var mergedAt: Date
    public var absorbed: AbsorbedProfile
    public var survivorBefore: ProfileCore
    public var survivorAfter: ProfileCore
    public var survivorFingerprintBefore: Fingerprint
    public var movedPeripheralIDs: [UUID]
    public var movedAddressIDs: [UUID]
    public var movedLogIDs: [UUID]
    /// Journal entries and snapshots that moved (nil in records made before experiment mode).
    public var movedExperimentIDs: [UUID]?
    public var movedSnapshotIDs: [UUID]?

    public init(id: UUID, mergedAt: Date, absorbed: AbsorbedProfile, survivorBefore: ProfileCore,
                survivorAfter: ProfileCore, survivorFingerprintBefore: Fingerprint, movedPeripheralIDs: [UUID],
                movedAddressIDs: [UUID], movedLogIDs: [UUID]) {
        self.id = id
        self.mergedAt = mergedAt
        self.absorbed = absorbed
        self.survivorBefore = survivorBefore
        self.survivorAfter = survivorAfter
        self.survivorFingerprintBefore = survivorFingerprintBefore
        self.movedPeripheralIDs = movedPeripheralIDs
        self.movedAddressIDs = movedAddressIDs
        self.movedLogIDs = movedLogIDs
    }
}

public struct BackupSighting: Sendable, Hashable, Codable {
    public var peripheralID: UUID
    public var timestamp: Date
    public var rssi: Int
    public var latitude: Double?
    public var longitude: Double?
    public var horizontalAccuracy: Double?
    public var payloadHash: String

    public init(peripheralID: UUID, timestamp: Date, rssi: Int, latitude: Double? = nil, longitude: Double? = nil,
                horizontalAccuracy: Double? = nil, payloadHash: String) {
        self.peripheralID = peripheralID
        self.timestamp = timestamp
        self.rssi = rssi
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.payloadHash = payloadHash
    }
}

public struct BackupScanSession: Sendable, Hashable, Codable {
    public var id: UUID
    public var start: Date
    public var end: Date?

    public init(id: UUID, start: Date, end: Date?) {
        self.id = id
        self.start = start
        self.end = end
    }
}

public enum BackupCoding {
    /// ISO 8601 with milliseconds, readable in any text editor.
    static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateStyle.format(date))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            if let date = try? dateStyle.parse(string) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(string) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(string)"))
        }
        return decoder
    }
}
