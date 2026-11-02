import Foundation

public enum Hex {
    /// "0A 1B FF" style, easy to read and to line up byte positions.
    public static func spaced(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// "0A1BFF" style, compact for CSV and IDs.
    public static func compact(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    /// Parses "0A1BFF", "0a 1b ff" or "0A:1B:FF". Returns nil for anything else.
    public static func data(from string: String) -> Data? {
        let digits = string.filter { !" :-".contains($0) }
        guard digits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
}
