import Foundation

/// Shows the same bytes several ways at once, because a characteristic value
/// has no type information: 2 bytes could be a number, two letters, or flags.
public struct InterpretedValue: Sendable, Hashable {
    public struct Number: Sendable, Hashable, Identifiable {
        public var label: String   // e.g. "uint16 LE"
        public var value: String
        public var id: String { label }
    }

    public var hex: String
    /// Printable ASCII with "." for everything else (like a hex editor).
    public var ascii: String
    /// The bytes as UTF-8 text, only when they decode cleanly and look like text.
    public var text: String?
    public var numbers: [Number]
}

public enum ValueInterpreter {
    public static func interpret(_ data: Data) -> InterpretedValue {
        let bytes = [UInt8](data)
        let ascii = String(bytes.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "." })
        var text: String?
        if !bytes.isEmpty, let decoded = String(data: data, encoding: .utf8) {
            let trimmed = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            let printable = trimmed.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }
            if printable, !trimmed.isEmpty { text = trimmed }
        }
        return InterpretedValue(hex: Hex.spaced(data), ascii: ascii, text: text, numbers: numbers(bytes))
    }

    /// Integer readings for 1, 2, 4 and 8 byte values. Bluetooth sends almost
    /// everything little-endian (LE), so LE comes first; BE is shown in case.
    static func numbers(_ bytes: [UInt8]) -> [InterpretedValue.Number] {
        var result: [InterpretedValue.Number] = []
        func add(_ label: String, _ value: CustomStringConvertible) {
            result.append(.init(label: label, value: value.description))
        }
        func uint(_ bytes: [UInt8]) -> UInt64 { bytes.enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) } }

        switch bytes.count {
        case 1:
            add("uint8", bytes[0])
            add("int8", Int8(bitPattern: bytes[0]))
        case 2:
            let le = UInt16(uint(bytes)), be = UInt16(uint(bytes.reversed()))
            add("uint16 LE", le); add("int16 LE", Int16(bitPattern: le))
            add("uint16 BE", be); add("int16 BE", Int16(bitPattern: be))
        case 4:
            let le = UInt32(uint(bytes)), be = UInt32(uint(bytes.reversed()))
            add("uint32 LE", le); add("int32 LE", Int32(bitPattern: le))
            add("float32 LE", Float(bitPattern: le))
            add("uint32 BE", be); add("int32 BE", Int32(bitPattern: be))
        case 8:
            let le = uint(bytes), be = uint(bytes.reversed())
            add("uint64 LE", le); add("int64 LE", Int64(bitPattern: le))
            add("uint64 BE", be)
        default:
            break
        }
        // For other lengths, still read the first bytes so something useful shows.
        if bytes.count > 2, bytes.count != 4, bytes.count != 8 {
            add("first byte uint8", bytes[0])
            add("first 2 bytes uint16 LE", UInt16(uint(Array(bytes.prefix(2)))))
        }
        return result
    }
}
