import Foundation

/// Plain-English names for the numbers Bluetooth uses.
///
/// The Bluetooth SIG assigns:
/// - 16-bit UUIDs for standard *services* (a group of related values, e.g.
///   "Battery Service" = 180F) and *characteristics* (one value inside a
///   service, e.g. "Battery Level" = 2A19);
/// - 16-bit *company identifiers*, which start every manufacturer data blob
///   (e.g. 0x004C = Apple).
///
/// Bundled data comes from the Nordic Semiconductor bluetooth-numbers-database
/// (MIT licensed, mirrors the SIG lists) plus the SIG's member UUID list. See
/// `Resources/README.md`.
public struct BluetoothNames: Sendable {
    public let services: [String: String]
    public let characteristics: [String: String]
    public let descriptors: [String: String]
    public let companies: [UInt16: String]

    public init(
        services: [String: String] = [:],
        characteristics: [String: String] = [:],
        descriptors: [String: String] = [:],
        companies: [UInt16: String] = [:]
    ) {
        self.services = services
        self.characteristics = characteristics
        self.descriptors = descriptors
        self.companies = companies
    }

    /// The bundled lists, loaded once.
    public static let bundled: BluetoothNames = {
        func load(_ name: String) -> [String: String] {
            guard let url = Bundle.module.url(forResource: name, withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data)
            else { return [:] }
            return dict
        }
        var companies: [UInt16: String] = [:]
        for (code, name) in load("companies") {
            if let id = UInt16(code) { companies[id] = name }
        }
        return BluetoothNames(
            services: load("services"),
            characteristics: load("characteristics"),
            descriptors: load("descriptors"),
            companies: companies
        )
    }()

    public func serviceName(_ uuid: String) -> String? { services[UUIDNames.normalize(uuid)] }
    public func characteristicName(_ uuid: String) -> String? { characteristics[UUIDNames.normalize(uuid)] }
    public func descriptorName(_ uuid: String) -> String? { descriptors[UUIDNames.normalize(uuid)] }
    public func companyName(_ id: UInt16) -> String? { companies[id] }

    /// "0x004C" style label for a company ID.
    public static func companyIDLabel(_ id: UInt16) -> String { String(format: "0x%04X", id) }
}

public enum UUIDNames {
    /// The "Bluetooth base UUID". A 16-bit UUID like 180F is shorthand for
    /// 0000180F-0000-1000-8000-00805F9B34FB.
    static let baseSuffix = "-0000-1000-8000-00805F9B34FB"

    /// Uppercases a UUID and shortens base-UUID forms to their 16-bit (or 32-bit) form,
    /// so "0000180f-0000-1000-8000-00805f9b34fb" and "180f" both become "180F".
    public static func normalize(_ uuid: String) -> String {
        let upper = uuid.uppercased()
        guard upper.count == 36, upper.hasSuffix(baseSuffix) else { return upper }
        let prefix = String(upper.prefix(8))
        return prefix.hasPrefix("0000") ? String(prefix.dropFirst(4)) : prefix
    }
}
