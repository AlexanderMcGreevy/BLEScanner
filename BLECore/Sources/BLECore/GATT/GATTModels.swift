import Foundation

// GATT ("Generic Attribute Profile") is what a device exposes once you connect:
//
//   Service            a group of related values   e.g. Battery Service (180F)
//     Characteristic   one value you can read/subscribe to   e.g. Battery Level (2A19)
//       Descriptor     metadata about that value   e.g. "notifications on/off" (2902)
//
// These are plain values so they can be saved, exported and shown without
// touching CoreBluetooth.

public enum GATTProperty: String, Sendable, Hashable, Codable, CaseIterable {
    case broadcast, read, writeWithoutResponse, write, notify, indicate
    case authenticatedSignedWrites, extendedProperties

    public var label: String {
        switch self {
        case .writeWithoutResponse: "write (no response)"
        case .authenticatedSignedWrites: "signed write"
        case .extendedProperties: "extended"
        default: rawValue
        }
    }
}

public struct GATTDescriptorInfo: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var uuid: String
    public init(id: String, uuid: String) {
        self.id = id
        self.uuid = UUIDNames.normalize(uuid)
    }
}

public struct GATTCharacteristicInfo: Sendable, Hashable, Codable, Identifiable {
    /// Position-based ID ("s2.c0") because a device can have two characteristics with the same UUID.
    public var id: String
    public var uuid: String
    public var properties: [GATTProperty]
    public var descriptors: [GATTDescriptorInfo]
    public var lastValue: Data?
    public var lastValueAt: Date?
    /// The last read error, shown plainly (e.g. "Authentication is insufficient").
    public var lastError: String?
    /// The device's own name for this characteristic (its "user description", descriptor 2901), if it has one.
    public var userDescription: String?

    public init(id: String, uuid: String, properties: [GATTProperty], descriptors: [GATTDescriptorInfo] = [],
                lastValue: Data? = nil, lastValueAt: Date? = nil, lastError: String? = nil) {
        self.id = id
        self.uuid = UUIDNames.normalize(uuid)
        self.properties = properties
        self.descriptors = descriptors
        self.lastValue = lastValue
        self.lastValueAt = lastValueAt
        self.lastError = lastError
    }

    public var canRead: Bool { properties.contains(.read) }
    public var canWrite: Bool { properties.contains(.write) || properties.contains(.writeWithoutResponse) }
    public var canSubscribe: Bool { properties.contains(.notify) || properties.contains(.indicate) }
}

public struct GATTServiceInfo: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var uuid: String
    public var isPrimary: Bool
    public var characteristics: [GATTCharacteristicInfo]

    public init(id: String, uuid: String, isPrimary: Bool, characteristics: [GATTCharacteristicInfo]) {
        self.id = id
        self.uuid = UUIDNames.normalize(uuid)
        self.isPrimary = isPrimary
        self.characteristics = characteristics
    }
}

/// The service tree plus the last value read for each characteristic, saved on the profile.
public struct GATTSnapshot: Sendable, Hashable, Codable {
    public var capturedAt: Date
    public var services: [GATTServiceInfo]

    public init(capturedAt: Date, services: [GATTServiceInfo]) {
        self.capturedAt = capturedAt
        self.services = services
    }

    public var characteristicCount: Int { services.reduce(0) { $0 + $1.characteristics.count } }
}

/// One value received from a characteristic (a read result or a notification).
public struct LogEntry: Sendable, Hashable, Codable {
    public var timestamp: Date
    public var value: Data
    public init(timestamp: Date, value: Data) {
        self.timestamp = timestamp
        self.value = value
    }
}
