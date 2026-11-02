import Foundation

/// Everything iOS tells us about one advertising packet, as a plain value.
///
/// BLE devices "advertise": they broadcast a small packet (up to 31 bytes,
/// plus an optional "scan response") several times a second so phones can find
/// them without connecting. iOS parses those bytes for us and hands over a
/// dictionary (`advertisementData`). We never see the raw bytes or the real
/// hardware address.
///
/// This struct is the Sendable copy of that dictionary. RSSI (signal strength)
/// is not part of it, because RSSI describes the reception, not the payload.
public struct AdvertisementSnapshot: Sendable, Hashable, Codable {
    /// The name the device puts in its advertisement (may differ from the name iOS caches).
    public var localName: String?
    /// Manufacturer-specific data. The first two bytes are the company ID (little-endian).
    public var manufacturerData: Data?
    /// Service data, keyed by service UUID string ("FEAA", or a full 128-bit UUID).
    public var serviceData: [String: Data]
    /// Services the device says it offers.
    public var serviceUUIDs: [String]
    /// Services that did not fit in the packet (an Apple-specific "overflow" area).
    public var overflowServiceUUIDs: [String]
    /// Services the device is looking for on *other* devices.
    public var solicitedServiceUUIDs: [String]
    /// Transmit power in dBm, if the device reports it.
    public var txPowerLevel: Int?
    /// Whether the device accepts connections.
    public var isConnectable: Bool?

    public init(
        localName: String? = nil,
        manufacturerData: Data? = nil,
        serviceData: [String: Data] = [:],
        serviceUUIDs: [String] = [],
        overflowServiceUUIDs: [String] = [],
        solicitedServiceUUIDs: [String] = [],
        txPowerLevel: Int? = nil,
        isConnectable: Bool? = nil
    ) {
        self.localName = localName
        self.manufacturerData = manufacturerData
        self.serviceData = Dictionary(uniqueKeysWithValues: serviceData.map { (UUIDNames.normalize($0.key), $0.value) })
        self.serviceUUIDs = serviceUUIDs.map(UUIDNames.normalize)
        self.overflowServiceUUIDs = overflowServiceUUIDs.map(UUIDNames.normalize)
        self.solicitedServiceUUIDs = solicitedServiceUUIDs.map(UUIDNames.normalize)
        self.txPowerLevel = txPowerLevel
        self.isConnectable = isConnectable
    }

    /// The Bluetooth company identifier from the first two bytes of manufacturer data.
    public var companyID: UInt16? {
        guard let data = manufacturerData, data.count >= 2 else { return nil }
        let bytes = [UInt8](data)
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
    }

    /// True when nothing at all was advertised besides the packet itself.
    public var isEmpty: Bool {
        localName == nil && manufacturerData == nil && serviceData.isEmpty && serviceUUIDs.isEmpty
            && overflowServiceUUIDs.isEmpty && solicitedServiceUUIDs.isEmpty && txPowerLevel == nil
    }

    /// A short hash that is the same for identical payloads on every launch.
    /// (Swift's built-in `hashValue` changes per launch, so it cannot be stored.)
    public var payloadHash: String {
        var bytes: [UInt8] = []
        func add(_ tag: UInt8, _ data: Data) {
            bytes.append(tag)
            withUnsafeBytes(of: UInt32(data.count).littleEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: data)
        }
        func add(_ tag: UInt8, _ string: String) { add(tag, Data(string.utf8)) }
        if let localName { add(1, localName) }
        if let manufacturerData { add(2, manufacturerData) }
        for key in serviceData.keys.sorted() {
            add(3, key)
            add(4, serviceData[key]!)
        }
        for uuid in serviceUUIDs.sorted() { add(5, uuid) }
        for uuid in overflowServiceUUIDs.sorted() { add(6, uuid) }
        for uuid in solicitedServiceUUIDs.sorted() { add(7, uuid) }
        if let txPowerLevel { add(8, String(txPowerLevel)) }
        if let isConnectable { add(9, isConnectable ? "1" : "0") }
        return String(format: "%016llx", FNV1a.hash(bytes))
    }
}

extension AdvertisementSnapshot {
    /// The dictionary keys CoreBluetooth uses. These are the string values of
    /// `CBAdvertisementData...Key` constants, checked against the iOS 26.5 SDK.
    public enum Key {
        public static let localName = "kCBAdvDataLocalName"
        public static let manufacturerData = "kCBAdvDataManufacturerData"
        public static let serviceData = "kCBAdvDataServiceData"
        public static let serviceUUIDs = "kCBAdvDataServiceUUIDs"
        public static let overflowServiceUUIDs = "kCBAdvDataOverflowServiceUUIDs"
        public static let solicitedServiceUUIDs = "kCBAdvDataSolicitedServiceUUIDs"
        public static let txPowerLevel = "kCBAdvDataTxPowerLevel"
        public static let isConnectable = "kCBAdvDataIsConnectable"
    }

    /// Builds a snapshot from an `advertisementData`-style dictionary.
    ///
    /// CoreBluetooth puts `CBUUID` objects in the dictionary; BLECore cannot
    /// import CoreBluetooth, so the scanner converts them to strings first
    /// (`describeUUID` lets the caller do that conversion). Unknown keys and
    /// values of the wrong type are ignored.
    public init(dictionary: [String: Any], describeUUID: (Any) -> String? = { $0 as? String }) {
        func uuids(_ key: String) -> [String] {
            (dictionary[key] as? [Any])?.compactMap(describeUUID) ?? []
        }
        var serviceData: [String: Data] = [:]
        if let raw = dictionary[Key.serviceData] as? [AnyHashable: Any] {
            for (key, value) in raw {
                if let uuid = describeUUID(key.base), let data = value as? Data {
                    serviceData[uuid] = data
                }
            }
        }
        self.init(
            localName: dictionary[Key.localName] as? String,
            manufacturerData: dictionary[Key.manufacturerData] as? Data,
            serviceData: serviceData,
            serviceUUIDs: uuids(Key.serviceUUIDs),
            overflowServiceUUIDs: uuids(Key.overflowServiceUUIDs),
            solicitedServiceUUIDs: uuids(Key.solicitedServiceUUIDs),
            txPowerLevel: (dictionary[Key.txPowerLevel] as? NSNumber)?.intValue,
            isConnectable: (dictionary[Key.isConnectable] as? NSNumber)?.boolValue
        )
    }
}

/// 64-bit FNV-1a: a tiny, stable, non-cryptographic hash.
enum FNV1a {
    static func hash(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return hash
    }
}
