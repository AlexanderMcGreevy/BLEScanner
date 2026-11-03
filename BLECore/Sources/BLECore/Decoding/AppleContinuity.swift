import Foundation

/// Apple's manufacturer data (company ID 0x004C) is a list of "Continuity"
/// messages: one type byte, one length byte, then that many bytes. The types
/// are not documented by Apple; these names come from public reverse-
/// engineering work (Furious MAC, "Handoff All Your Privacy", AirGuard).
public enum AppleContinuity {
    public static let companyID: UInt16 = 0x004C

    public struct Message: Sendable, Hashable {
        public var type: UInt8
        public var payload: Data
        public var name: String { AppleContinuity.typeNames[type] ?? String(format: "Apple message type 0x%02X", type) }
    }

    static let typeNames: [UInt8: String] = [
        0x02: "iBeacon",
        0x03: "AirPrint",
        0x05: "AirDrop",
        0x06: "HomeKit",
        0x07: "AirPods / Beats status",
        0x08: "Hey Siri",
        0x09: "AirPlay target",
        0x0A: "AirPlay source",
        0x0B: "Watch unlock (Magic Switch)",
        0x0C: "Handoff",
        0x0D: "Wi-Fi settings (tethering target)",
        0x0E: "Instant Hotspot (tethering source)",
        0x0F: "Nearby Action",
        0x10: "Nearby Info",
        0x12: "Find My",
    ]

    /// The messages in a manufacturer data field, or nil when it isn't Apple's
    /// (or doesn't parse cleanly as type/length/value).
    public static func messages(in manufacturerData: Data?) -> [Message]? {
        guard let data = manufacturerData, data.count >= 4 else { return nil }
        let bytes = [UInt8](data)
        guard UInt16(bytes[0]) | UInt16(bytes[1]) << 8 == companyID else { return nil }
        var messages: [Message] = []
        var index = 2
        while index + 1 < bytes.count {
            let type = bytes[index], length = Int(bytes[index + 1])
            let start = index + 2
            guard start + length <= bytes.count else { return messages.isEmpty ? nil : messages }
            messages.append(Message(type: type, payload: Data(bytes[start..<start + length])))
            index = start + length
        }
        return messages.isEmpty ? nil : messages
    }

    /// A short "what is this" for an Apple broadcast, based on the message types.
    public static func kind(of manufacturerData: Data?) -> String? {
        guard let messages = messages(in: manufacturerData) else { return nil }
        let types = Set(messages.map(\.type))
        if let findMy = messages.first(where: { $0.type == 0x12 }) {
            // A full-length Find My message carries the item's public key, which
            // AirTags and other Find My items only send when away from their owner.
            return findMy.payload.count >= 22 ? "Find My item away from its owner" : "Find My item near its owner"
        }
        if types.contains(0x07) { return "AirPods or Beats" }
        if types.contains(0x02) { return "iBeacon" }
        if types.contains(0x09) || types.contains(0x0A) { return "AirPlay device (Apple TV, HomePod, Mac)" }
        if types.contains(0x10) || types.contains(0x0C) || types.contains(0x0F) || types.contains(0x05) {
            return "iPhone, iPad, Mac or Watch"
        }
        return messages.first.map { "Apple device (\($0.name))" }
    }
}
