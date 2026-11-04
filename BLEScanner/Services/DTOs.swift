import BLECore
import Foundation

// Small Sendable values that cross between the persistence actor, the
// recorder and the UI. SwiftData objects never leave the persistence actor.

struct GeoFix: Sendable, Hashable {
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var timestamp: Date
}

/// A packet the recorder decided to store.
struct PendingSighting: Sendable {
    var peripheralID: UUID
    var peripheralName: String?
    var timestamp: Date
    var rssi: Int
    var advertisement: AdvertisementSnapshot
    /// The peripheral ID this one took over from (same device, new address), if any.
    var linkedFrom: UUID? = nil
}

/// What the live list needs to know about a device's saved profile.
struct ProfileBadge: Sendable, Hashable {
    var profileID: UUID
    var nickname: String?
    var isStarred: Bool
    var isPinned: Bool = false
    var category: DeviceCategory
    var categoryIsGuess: Bool
    var firstSeen: Date
}

struct ProfileSummary: Sendable, Hashable, Identifiable {
    var id: UUID
    var nickname: String?
    var name: String?
    var category: DeviceCategory
    var categoryIsGuess: Bool
    var isStarred: Bool
    var firstSeen: Date
    var lastSeen: Date
    var sightingCount: Int
    var companyID: UInt16?
    var peripheralIDs: [UUID]
    /// Nickname, notes, a chosen category, a GATT read or a pin.
    var hasOwnerEdits: Bool = false
    var isPinned: Bool = false

    var displayName: String { DisplayName.make(nickname: nickname, name: name, companyID: companyID) }

    /// Heard only for a few minutes and never touched: most likely someone walking past.
    var isPasserBy: Bool {
        !isStarred && !hasOwnerEdits && lastSeen.timeIntervalSince(firstSeen) < ProfileSummary.passerByDuration
    }

    static let passerByDuration: TimeInterval = 5 * 60
}

/// One iOS peripheral ID inside a profile. A device that changes its address has several.
struct PeripheralIDInfo: Sendable, Hashable, Identifiable {
    var id: UUID
    var firstSeen: Date
}

enum DisplayName {
    static func make(nickname: String?, name: String?, companyID: UInt16?) -> String {
        if let nickname, !nickname.isEmpty { return nickname }
        if let name, !name.isEmpty { return name }
        if let companyID, let company = BluetoothNames.bundled.companyName(companyID) {
            return "No name (\(company))"
        }
        return "No name"
    }
}

struct MergeHistoryItem: Sendable, Hashable, Identifiable {
    var id: UUID
    var mergedAt: Date
    var absorbedLabel: String
}

struct MergeSuggestionInfo: Sendable, Hashable, Identifiable {
    var suggestion: MergeSuggestion
    var keepLabel: String
    var absorbLabel: String
    /// Either profile is "My device": merging asks whether the result stays pinned.
    var involvesPinned: Bool = false
    var id: String { suggestion.id }
}

/// The fast-changing parts of the detail screen.
struct ProfileDetail: Sendable, Hashable {
    var summary: ProfileSummary
    /// Oldest first.
    var peripheralIDInfos: [PeripheralIDInfo]
    var core: ProfileCore
    var categoryGuess: DeviceCategory
    var fingerprint: Fingerprint
    var addresses: [BackupAddress]
    var savedLogs: [BackupSavedLog]
    var merges: [MergeHistoryItem]
    var suggestions: [MergeSuggestionInfo]
}

struct RSSIPoint: Sendable, Hashable, Identifiable {
    var time: Date
    var rssi: Int
    var id: Date { time }
}

struct LocatedSighting: Sendable, Hashable, Identifiable {
    var time: Date
    var rssi: Int
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double?
    var id: Date { time }
}

/// The heavier, history-based parts of the detail screen.
struct ProfileHistory: Sendable, Hashable {
    /// Distinct recent payloads, oldest first (for the byte highlighter and address finder).
    var recentAdvertisements: [AdvertisementSnapshot]
    /// The payload of every recent stored sighting, oldest first (for counting repeats).
    var recentSightingAdvertisements: [AdvertisementSnapshot]
    var rssiPoints: [RSSIPoint]
    var strongest: LocatedSighting?
    var located: [LocatedSighting]
    var presenceTimes: [Date]
    var scanSessions: [DateInterval]
    var storedSightings: Int
}

struct StorageStats: Sendable, Hashable {
    var profiles: Int
    var sightings: Int
    var payloads: Int
    var bytesOnDisk: Int64
}

struct ImportResult: Sendable, Hashable {
    var profilesAdded: Int
    var profilesSkipped: Int
    var sightingsAdded: Int
}

/// A write prepared from the journal or a known command, waiting for the
/// owner to open the device's explorer. Opening it never sends anything.
struct WriteDraft: Sendable, Hashable {
    var profileID: UUID
    var target: CharacteristicRef
    var bytes: Data
    var writeType: WriteType
}
