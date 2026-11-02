import Foundation

/// The CSV export: one row per stored sighting, for spreadsheets.
public enum SightingsCSV {
    public static let header = [
        "profile_id", "nickname", "name", "category", "peripheral_id", "timestamp", "rssi",
        "latitude", "longitude", "accuracy_m", "company_id", "manufacturer_data_hex", "service_uuids", "tx_power",
    ]

    public static func make(from document: BackupDocument) -> String {
        var lines = [header.joined(separator: ",")]
        let timeStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        for profile in document.profiles {
            let category = (profile.core.categoryOverride ?? profile.categoryGuess).rawValue
            for sighting in profile.sightings.sorted(by: { $0.timestamp < $1.timestamp }) {
                let payload = document.payloads[sighting.payloadHash]
                let fields: [String] = [
                    profile.id.uuidString,
                    profile.core.nickname ?? "",
                    payload?.localName ?? profile.fingerprint.name ?? "",
                    category,
                    sighting.peripheralID.uuidString,
                    timeStyle.format(sighting.timestamp),
                    String(sighting.rssi),
                    sighting.latitude.map { String($0) } ?? "",
                    sighting.longitude.map { String($0) } ?? "",
                    sighting.horizontalAccuracy.map { String(Int($0)) } ?? "",
                    payload?.companyID.map(BluetoothNames.companyIDLabel) ?? "",
                    payload?.manufacturerData.map(Hex.compact) ?? "",
                    payload?.serviceUUIDs.joined(separator: " ") ?? "",
                    payload?.txPowerLevel.map { String($0) } ?? "",
                ]
                lines.append(fields.map(escape).joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Quotes a field if it contains a comma, quote or newline (RFC 4180).
    public static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
