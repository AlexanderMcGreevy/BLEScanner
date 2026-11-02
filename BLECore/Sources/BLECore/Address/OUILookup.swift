import Foundation

/// Vendor lookup for the first three bytes of a public address (the "OUI",
/// Organizationally Unique Identifier, which the IEEE sells to manufacturers).
public struct OUILookup: Sendable {
    let table: [UInt32: String]

    public init(table: [UInt32: String]) {
        self.table = table
    }

    /// Parses "AABBCC<TAB>Vendor name" lines.
    public init(tsv: String) {
        var table: [UInt32: String] = [:]
        for line in tsv.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, let key = UInt32(parts[0], radix: 16) { table[key] = String(parts[1]) }
        }
        self.table = table
    }

    /// The bundled IEEE list (about 40,000 vendors), loaded on first use.
    public static let bundled: OUILookup = {
        guard let url = Bundle.module.url(forResource: "oui", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return OUILookup(table: [:]) }
        return OUILookup(tsv: text)
    }()

    public func vendor(for bytes: [UInt8]) -> String? {
        guard bytes.count >= 3 else { return nil }
        // Bit 1 of the first byte marks a "locally administered" (made-up) address,
        // bit 0 a multicast address. Neither can be a vendor's real address.
        guard bytes[0] & 0b11 == 0 else { return nil }
        return table[UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2])]
    }

    public var count: Int { table.count }

    /// Does the vendor name plausibly match the company ID's name or the device name?
    /// ("Shenzhen Intellirocks Tech" vs. "Govee_H5075" does not; "Xiaomi Communications" vs. "Xiaomi Inc." does.)
    public static func vendorAgrees(_ vendor: String, companyName: String?, localName: String?) -> Bool {
        let stopWords: Set<String> = [
            "inc", "ltd", "co", "corp", "corporation", "company", "technology", "technologies", "tech",
            "electronics", "electronic", "limited", "the", "gmbh", "llc", "international", "industries",
            "shenzhen", "group", "holdings", "systems", "communications", "communication", "information",
            "digital", "and", "mobile", "devices", "products", "network", "networks", "hangzhou", "guangdong",
            "beijing", "shanghai", "science", "trading", "manufacturing", "intelligent", "smart",
        ]
        let tokens = vendor.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) }
        let haystack = [companyName, localName].compactMap { $0?.lowercased() }
        return tokens.contains { token in haystack.contains { $0.contains(token) } }
    }
}
