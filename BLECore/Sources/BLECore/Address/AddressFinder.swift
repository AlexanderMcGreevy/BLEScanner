import Foundation

/// A sequence of bytes that might be the device's real hardware address.
public struct AddressCandidate: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable { case full, partial }

    public var kind: Kind
    /// The address bytes in written order. 6 bytes for `.full`, 2–3 for `.partial` (the last bytes).
    public var bytes: [UInt8]
    public var source: AddressSource
    /// Where exactly: "Manufacturer data", "Service data FEAA", "Name", "Characteristic 2A23".
    public var field: String
    /// Which bytes of that field it came from, so the UI can highlight them.
    public var byteRange: Range<Int>?
    /// True when the bytes appear in the field in reverse order (little-endian, the usual BLE order).
    public var reversedInField: Bool
    public var vendor: String?
    public var confidence: AddressConfidence
    public var reason: String
    /// How many sightings contained it.
    public var occurrences: Int

    public var display: String {
        let hex = bytes.map { String(format: "%02X", $0) }
        return kind == .full ? hex.joined(separator: ":")
            : (Array(repeating: "··", count: 6 - hex.count) + hex).joined(separator: ":")
    }

    public var id: String { "\(display)|\(field)|\(byteRange.map { "\($0.lowerBound)" } ?? "-")" }

    /// The address type a full candidate would have, guessed from its bytes.
    public var inferredType: AddressType {
        guard kind == .full else { return .unknown }
        if vendor != nil { return .public }
        return AddressType.randomSubtype(mostSignificantByte: bytes[0]) == .randomStatic ? .randomStatic : .unknown
    }
}

/// Route A of Part 2: look for 6-byte sequences that could be an address,
/// in both byte orders, inside what a device broadcasts and exposes.
///
/// Confidence rules (nothing here is ever "confirmed"):
/// - **likely**: the first 3 bytes are a registered vendor prefix that agrees
///   with the company ID or the name; or the candidate turns up consistently
///   across many sightings while the rest of the payload changes.
/// - **possible**: a registered vendor prefix that does not agree, seen a few
///   times; or a random-static-looking sequence that stays put across sightings.
/// - **partial**: only a suffix, e.g. the "9C1A" at the end of "Govee_H5075_9C1A".
public enum AddressFinder {
    /// Distinct payloads a non-vendor sequence must survive unchanged to be "possible".
    static let consistentPayloads = 3
    /// ... and to be "likely" when it also has a vendor prefix that does not agree.
    static let manyPayloads = 5
    /// Sightings a vendor-prefixed (non-agreeing) sequence needs to be "possible".
    static let vendorOccurrences = 3
    /// Cap on non-vendor candidates per field, to keep noise down.
    static let maxUnregisteredPerField = 3

    // MARK: Broadcasts

    /// Analyzes one device's recent advertisements (newest last).
    public static func candidates(in snapshots: [AdvertisementSnapshot], names: BluetoothNames = .bundled,
                                  oui: OUILookup = .bundled) -> [AddressCandidate] {
        let latest = snapshots.last
        let companyName = latest?.companyID.flatMap(names.companyName)
        let localName = snapshots.reversed().compactMap(\.localName).first

        struct Key: Hashable { var field: String; var offset: Int; var reversed: Bool; var bytes: [UInt8] }
        var occurrences: [Key: Int] = [:]
        var distinctPayloads: [Key: Set<Data>] = [:]

        for snapshot in snapshots {
            var fields: [(String, Data)] = []
            if let data = snapshot.manufacturerData { fields.append(("Manufacturer data", data)) }
            for key in snapshot.serviceData.keys.sorted() { fields.append(("Service data \(key)", snapshot.serviceData[key]!)) }
            for (field, data) in fields {
                for window in windows(in: data) {
                    let key = Key(field: field, offset: window.offset, reversed: window.reversed, bytes: window.bytes)
                    occurrences[key, default: 0] += 1
                    distinctPayloads[key, default: []].insert(data)
                }
            }
        }

        var results: [AddressCandidate] = []
        var unregisteredPerField: [String: Int] = [:]
        for (key, count) in occurrences.sorted(by: { ($0.value, $0.key.offset) > ($1.value, $1.key.offset) }) {
            let distinct = distinctPayloads[key]?.count ?? 0
            let vendor = oui.vendor(for: key.bytes)
            var confidence: AddressConfidence?
            var reason = ""
            if let vendor {
                if OUILookup.vendorAgrees(vendor, companyName: companyName, localName: localName) {
                    confidence = .likely
                    reason = "Starts with \(vendor)'s vendor prefix, which matches the device's company or name"
                } else if distinct >= manyPayloads {
                    confidence = .likely
                    reason = "Starts with \(vendor)'s vendor prefix and stays the same across \(distinct) different broadcasts"
                } else if count >= vendorOccurrences {
                    confidence = .possible
                    reason = "Starts with a registered vendor prefix (\(vendor)), but that vendor doesn't match the device"
                }
            } else if AddressType.randomSubtype(mostSignificantByte: key.bytes[0]) == .randomStatic,
                      distinct >= consistentPayloads,
                      unregisteredPerField[key.field, default: 0] < maxUnregisteredPerField {
                unregisteredPerField[key.field, default: 0] += 1
                confidence = .possible
                reason = "Looks like a random static address and stays the same across \(distinct) different broadcasts"
            }
            guard let confidence else { continue }
            results.append(AddressCandidate(
                kind: .full, bytes: key.bytes, source: .foundInBroadcast, field: key.field,
                byteRange: key.offset..<(key.offset + 6), reversedInField: key.reversed, vendor: vendor,
                confidence: confidence, reason: reason + (key.reversed ? " (stored in reverse byte order)" : ""),
                occurrences: count))
        }

        if let localName {
            results += candidates(inText: localName, field: "Name", source: .foundInName,
                                  companyName: companyName, oui: oui)
        }
        return sorted(dedupe(results))
    }

    // MARK: Characteristic values

    /// Looks inside a value read after connecting (bytes and, if it is text, the text).
    public static func candidates(inValue data: Data, field: String, companyName: String?, localName: String?,
                                  oui: OUILookup = .bundled) -> [AddressCandidate] {
        var results: [AddressCandidate] = []
        for window in windows(in: data) {
            guard let vendor = oui.vendor(for: window.bytes) else { continue }
            let agrees = OUILookup.vendorAgrees(vendor, companyName: companyName, localName: localName)
            results.append(AddressCandidate(
                kind: .full, bytes: window.bytes, source: .foundInReadableValue, field: field,
                byteRange: window.offset..<(window.offset + 6), reversedInField: window.reversed, vendor: vendor,
                confidence: agrees ? .likely : .possible,
                reason: agrees ? "Starts with \(vendor)'s vendor prefix, which matches the device"
                    : "Starts with a registered vendor prefix (\(vendor))",
                occurrences: 1))
        }
        if let text = String(data: data, encoding: .utf8) {
            results += candidates(inText: text, field: field, source: .foundInReadableValue,
                                  companyName: companyName, oui: oui, includePartial: false)
        }
        return sorted(dedupe(results))
    }

    // MARK: Text

    /// Finds "AA:BB:CC:DD:EE:FF", "AABBCCDDEEFF" and (optionally) trailing "9C1A" suffixes in text.
    static func candidates(inText text: String, field: String, source: AddressSource, companyName: String?,
                           oui: OUILookup, includePartial: Bool = true) -> [AddressCandidate] {
        var results: [AddressCandidate] = []
        let full = /(?:^|[^0-9A-Fa-f])((?:[0-9A-Fa-f]{2}[:\-]){5}[0-9A-Fa-f]{2}|[0-9A-Fa-f]{12})(?![0-9A-Fa-f])/
        for match in text.matches(of: full) {
            guard let data = Hex.data(from: String(match.1)), data.count == 6 else { continue }
            let bytes = [UInt8](data)
            guard looksLikeAddress(bytes) else { continue }
            let vendor = oui.vendor(for: bytes)
            let agrees = vendor.map { OUILookup.vendorAgrees($0, companyName: companyName, localName: text) } ?? false
            results.append(AddressCandidate(
                kind: .full, bytes: bytes, source: source, field: field, byteRange: nil, reversedInField: false,
                vendor: vendor, confidence: agrees ? .likely : .possible,
                reason: "Written out as text in the \(field.lowercased())" + (vendor.map { " (vendor prefix: \($0))" } ?? ""),
                occurrences: 1))
        }
        if includePartial, results.isEmpty,
           let match = text.firstMatch(of: /[ _\-:]([0-9A-Fa-f]{4}|[0-9A-Fa-f]{6})$/),
           match.1.contains(where: \.isNumber),
           let data = Hex.data(from: String(match.1)) {
            results.append(AddressCandidate(
                kind: .partial, bytes: [UInt8](data), source: source, field: field, byteRange: nil,
                reversedInField: false, vendor: nil, confidence: .partial,
                reason: "Many devices end their name with the last bytes of their address", occurrences: 1))
        }
        return results
    }

    // MARK: Helpers

    struct Window { var offset: Int; var reversed: Bool; var bytes: [UInt8] }

    /// Every 6-byte window, read forwards and backwards, skipping ones that cannot be addresses.
    static func windows(in data: Data) -> [Window] {
        let bytes = [UInt8](data)
        guard bytes.count >= 6 else { return [] }
        var result: [Window] = []
        for offset in 0...(bytes.count - 6) {
            let slice = Array(bytes[offset..<(offset + 6)])
            guard looksLikeAddress(slice) else { continue }
            result.append(Window(offset: offset, reversed: false, bytes: slice))
            let reversed = Array(slice.reversed())
            if reversed != slice { result.append(Window(offset: offset, reversed: true, bytes: reversed)) }
        }
        return result
    }

    /// Rules out obvious non-addresses: one repeated byte, or lots of 00/FF padding.
    static func looksLikeAddress(_ bytes: [UInt8]) -> Bool {
        guard Set(bytes).count > 2 else { return false }
        return bytes.filter { $0 == 0x00 }.count < 3 && bytes.filter { $0 == 0xFF }.count < 3
    }

    static func dedupe(_ candidates: [AddressCandidate]) -> [AddressCandidate] {
        var best: [String: AddressCandidate] = [:]
        let rank: [AddressConfidence: Int] = [.confirmed: 3, .likely: 2, .possible: 1, .partial: 0]
        for candidate in candidates {
            let key = candidate.display + candidate.field
            if let existing = best[key], rank[existing.confidence]! >= rank[candidate.confidence]! { continue }
            best[key] = candidate
        }
        return Array(best.values)
    }

    static func sorted(_ candidates: [AddressCandidate]) -> [AddressCandidate] {
        let rank: [AddressConfidence: Int] = [.confirmed: 3, .likely: 2, .possible: 1, .partial: 0]
        return candidates.sorted { (rank[$0.confidence]!, $0.occurrences, $0.id) > (rank[$1.confidence]!, $1.occurrences, $1.id) }
    }
}
