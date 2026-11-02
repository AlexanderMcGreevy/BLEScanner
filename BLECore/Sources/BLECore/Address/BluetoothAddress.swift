import Foundation

// Every Bluetooth radio has a 48-bit address, written AA:BB:CC:DD:EE:FF.
// iOS never shows it to apps. Part 2 of the app tries to find it anyway, by
// looking inside data the device chooses to broadcast or expose.

/// The kinds of Bluetooth LE address. Only public and random static
/// addresses stay the same over time; the private kinds rotate on purpose.
public enum AddressType: String, Sendable, Hashable, Codable, CaseIterable {
    /// Bought from the IEEE; the first 3 bytes identify the vendor (the "OUI").
    case `public`
    /// Random, but fixed until the device is reset. Top two bits are 11.
    case randomStatic
    /// Changes every few minutes; only paired devices can recognise it. Top bits 01.
    case resolvablePrivate
    /// Changes every few minutes, unrecognisable. Top bits 00.
    case nonResolvablePrivate
    /// Found inside data, so the type cannot be known for sure.
    case unknown

    public var label: String {
        switch self {
        case .public: "Public"
        case .randomStatic: "Random static"
        case .resolvablePrivate: "Resolvable private"
        case .nonResolvablePrivate: "Non-resolvable private"
        case .unknown: "Unknown type"
        }
    }

    /// Private addresses rotate, so they are stored but never used to match profiles.
    public var rotates: Bool { self == .resolvablePrivate || self == .nonResolvablePrivate }

    /// For an address known to be *random*, the top two bits give the kind.
    public static func randomSubtype(mostSignificantByte byte: UInt8) -> AddressType {
        switch byte >> 6 {
        case 0b11: .randomStatic
        case 0b01: .resolvablePrivate
        case 0b00: .nonResolvablePrivate
        default: .unknown   // 0b10 is reserved
        }
    }
}

public enum AddressSource: String, Sendable, Hashable, Codable, CaseIterable {
    case foundInBroadcast, foundInName, foundInReadableValue, fromCaptureImport

    public var label: String {
        switch self {
        case .foundInBroadcast: "Found in broadcast"
        case .foundInName: "Found in name"
        case .foundInReadableValue: "Found in readable value"
        case .fromCaptureImport: "From capture import"
        }
    }
}

public enum AddressConfidence: String, Sendable, Hashable, Codable, CaseIterable {
    /// Only the capture import (Route C) can confirm an address.
    case confirmed, likely, possible, partial
}

public struct BluetoothAddress: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Six bytes, most significant first (the order people write them in).
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.bytes = bytes
    }

    public init?(string: String) {
        guard let data = Hex.data(from: string), data.count == 6 else { return nil }
        bytes = [UInt8](data)
    }

    public var description: String { bytes.map { String(format: "%02X", $0) }.joined(separator: ":") }
    public var ouiPrefix: [UInt8] { Array(bytes.prefix(3)) }
}
