import Foundation

// Experiment mode: the one place the app may *send* bytes to a device.
//
// "Writing" a characteristic means sending it a value. A characteristic says
// which kinds of write it accepts:
//   write                  the device confirms it received the value ("write with response")
//   write without response the value is sent and nobody confirms ("write command")

/// Which characteristic, stable across connections. Position-based IDs
/// ("s2.c0") can change between connections; this can't.
public struct CharacteristicRef: Sendable, Hashable, Codable, Comparable {
    public var serviceUUID: String
    public var characteristicUUID: String
    /// Position among characteristics with this same UUID in this service, in
    /// discovery order (devices can repeat a UUID). Usually 0.
    public var instanceIndex: Int

    public init(serviceUUID: String, characteristicUUID: String, instanceIndex: Int = 0) {
        self.serviceUUID = UUIDNames.normalize(serviceUUID)
        self.characteristicUUID = UUIDNames.normalize(characteristicUUID)
        self.instanceIndex = instanceIndex
    }

    public static func < (a: CharacteristicRef, b: CharacteristicRef) -> Bool {
        (a.serviceUUID, a.characteristicUUID, a.instanceIndex) < (b.serviceUUID, b.characteristicUUID, b.instanceIndex)
    }

    /// Characteristic position ID ("s2.c0") → reference, for a discovered tree.
    public static func refs(in services: [GATTServiceInfo]) -> [String: CharacteristicRef] {
        var result: [String: CharacteristicRef] = [:]
        for service in services {
            var seen: [String: Int] = [:]
            for characteristic in service.characteristics {
                let index = seen[characteristic.uuid, default: 0]
                seen[characteristic.uuid] = index + 1
                result[characteristic.id] = CharacteristicRef(serviceUUID: service.uuid,
                                                              characteristicUUID: characteristic.uuid, instanceIndex: index)
            }
        }
        return result
    }

    /// "Battery Level (2A19)", plus "#2" when the UUID repeats.
    public var label: String {
        let name = BluetoothNames.bundled.characteristicName(characteristicUUID) ?? "Unknown characteristic"
        return "\(name) (\(characteristicUUID))" + (instanceIndex > 0 ? " #\(instanceIndex + 1)" : "")
    }
}

public enum WriteType: String, Sendable, Hashable, Codable, CaseIterable {
    case withResponse
    case withoutResponse

    public var label: String {
        switch self {
        case .withResponse: "Write with response"
        case .withoutResponse: "Write without response"
        }
    }

    public var explanation: String {
        switch self {
        case .withResponse: "The device confirms it got the value (or says why not), so you know it arrived."
        case .withoutResponse: "Sent with no confirmation. Faster, but you can't tell whether it arrived."
        }
    }

    public var property: GATTProperty {
        switch self {
        case .withResponse: .write
        case .withoutResponse: .writeWithoutResponse
        }
    }

    /// The types a characteristic accepts, with-response first (the default when both are allowed).
    public static func supported(by properties: [GATTProperty]) -> [WriteType] {
        allCases.filter { properties.contains($0.property) }
    }
}

/// Everything needed for exactly one write.
public struct WriteRequest: Sendable, Hashable, Codable {
    public var peripheralID: UUID
    public var target: CharacteristicRef
    /// Where the characteristic sits in this connection's tree ("s2.c0").
    public var characteristicID: String
    public var bytes: Data
    public var writeType: WriteType

    public init(peripheralID: UUID, target: CharacteristicRef, characteristicID: String, bytes: Data, writeType: WriteType) {
        self.peripheralID = peripheralID
        self.target = target
        self.characteristicID = characteristicID
        self.bytes = bytes
        self.writeType = writeType
    }
}

/// Typed hex ("01 ff", "0x01,0xFF", "01FF") → bytes, refusing anything that isn't whole bytes.
public enum HexInput {
    public enum Problem: Error, Hashable, Sendable {
        case empty
        case invalidCharacter(Character)
        case halfByte
        case tooLong(count: Int, maximum: Int)

        public var message: String {
            switch self {
            case .empty: "Type at least one byte, like 01."
            case .invalidCharacter(let c): "“\(c)” isn't a hex digit (0–9, A–F)."
            case .halfByte: "Each byte needs two hex digits (write 1 as 01)."
            case .tooLong(let count, let maximum): "\(count) bytes is more than this characteristic takes (\(maximum))."
            }
        }
    }

    public static func parse(_ text: String, maximumLength: Int? = nil) -> Result<Data, Problem> {
        var digits: [Character] = []
        var groups: [[Character]] = [[]]
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character == "0", next < text.endIndex, text[next] == "x" || text[next] == "X" {
                groups.append([])   // a "0x" prefix starts a new group
                index = text.index(after: next)
                continue
            }
            if character.isWhitespace || ",:-".contains(character) {
                groups.append([])
            } else if character.isHexDigit {
                groups[groups.count - 1].append(character)
                digits.append(character)
            } else {
                return .failure(.invalidCharacter(character))
            }
            index = next
        }
        let nonEmpty = groups.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return .failure(.empty) }
        // Separators are optional, but every group must be whole bytes.
        guard nonEmpty.allSatisfy({ $0.count % 2 == 0 }) else { return .failure(.halfByte) }
        var bytes: [UInt8] = []
        var pair: [Character] = []
        for digit in digits {
            pair.append(digit)
            if pair.count == 2 {
                bytes.append(UInt8(String(pair), radix: 16)!)
                pair.removeAll()
            }
        }
        if let maximumLength, bytes.count > maximumLength {
            return .failure(.tooLong(count: bytes.count, maximum: maximumLength))
        }
        return .success(Data(bytes))
    }
}

/// Plain-English meanings for the errors a write (or read) can come back with.
public enum DeviceErrorExplainer {
    public struct Explanation: Sendable, Hashable, Codable {
        public var name: String
        public var meaning: String
    }

    /// `domain` and `code` come from the `NSError` iOS returned.
    public static func explain(domain: String, code: Int) -> Explanation? {
        switch domain {
        case "CBATTErrorDomain":
            if let known = att[code] { return known }
            guard (0x80...0x9F).contains(code) else { return nil }
            return Explanation(name: String(format: "Device-specific error 0x%02X", code),
                               meaning: "The device refused with its own error code. Nobody but its maker knows exactly what it means; note it in the journal.")
        case "CBErrorDomain": return cb[code]
        default: return nil
        }
    }

    static let att: [Int: Explanation] = [
        1: .init(name: "Invalid handle", meaning: "The device doesn't recognise that characteristic any more. Reconnect and try again."),
        2: .init(name: "Read not permitted", meaning: "The device doesn't allow reading this value."),
        3: .init(name: "Write not permitted", meaning: "The device doesn't allow writing to this characteristic."),
        4: .init(name: "Invalid PDU", meaning: "The device couldn't make sense of the request."),
        5: .init(name: "Insufficient authentication", meaning: "The device wants to be paired first. iOS should show a pairing prompt; accept it and try again."),
        6: .init(name: "Request not supported", meaning: "The device doesn't support this kind of request on this characteristic."),
        7: .init(name: "Invalid offset", meaning: "The value was sent in pieces and the device didn't accept the position."),
        8: .init(name: "Insufficient authorization", meaning: "The device needs some kind of permission first (often its own app's login or handshake)."),
        9: .init(name: "Prepare queue full", meaning: "Too many long writes are waiting. Wait a moment and try again."),
        10: .init(name: "Attribute not found", meaning: "The characteristic isn't there."),
        11: .init(name: "Attribute not long", meaning: "This value can't be written in pieces; try fewer bytes."),
        12: .init(name: "Encryption key too short", meaning: "The pairing isn't strong enough for this device. Forget the device in iOS Bluetooth settings and pair again."),
        13: .init(name: "Invalid value length", meaning: "Wrong number of bytes for this characteristic. Try a different length."),
        14: .init(name: "Unlikely error", meaning: "The device refused for a reason it didn't explain."),
        15: .init(name: "Insufficient encryption", meaning: "The link must be encrypted, which needs pairing. Accept the iOS pairing prompt and try again."),
        16: .init(name: "Unsupported group type", meaning: "The device doesn't support that kind of request."),
        17: .init(name: "Insufficient resources", meaning: "The device is busy or out of memory. Wait and try again."),
    ]

    static let cb: [Int: Explanation] = [
        0: .init(name: "Unknown error", meaning: "iOS couldn't say what went wrong."),
        1: .init(name: "Invalid parameters", meaning: "iOS rejected the request before sending it."),
        2: .init(name: "Invalid handle", meaning: "The characteristic is no longer valid. Reconnect."),
        3: .init(name: "Not connected", meaning: "The device isn't connected. Reconnect and try again."),
        4: .init(name: "Out of space", meaning: "iOS ran out of room for the request."),
        5: .init(name: "Operation cancelled", meaning: "The request was cancelled, usually because the connection closed."),
        6: .init(name: "Connection timed out", meaning: "The device stopped answering. Move closer and reconnect."),
        7: .init(name: "Peripheral disconnected", meaning: "The device dropped the connection. That can itself be a reaction to what was sent; note it."),
        10: .init(name: "Connection failed", meaning: "iOS couldn't connect. Move closer and try again."),
        13: .init(name: "Operation not supported", meaning: "iOS doesn't support this here."),
        14: .init(name: "Pairing information removed", meaning: "The device forgot its pairing with this phone. Forget it in iOS Bluetooth settings, then pair again."),
        15: .init(name: "Encryption timed out", meaning: "Pairing didn't finish in time. Try again and accept the prompt promptly."),
    ]
}
