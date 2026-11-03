import Foundation

public enum DeviceCategory: String, Sendable, Codable, CaseIterable, Identifiable {
    case audio = "Audio"
    case lighting = "Lighting"
    case sensor = "Sensor"
    case tracker = "Tracker"
    case phoneOrWearable = "Phone/Wearable"
    case unknown = "Unknown"

    public var id: String { rawValue }
}

/// A rough guess at what kind of device this is. Always shown as a guess, and
/// the owner can override it.
public enum CategoryGuesser {
    /// Service UUID → category. Standard SIG services plus a few well-known
    /// company-assigned ones.
    static let services: [String: DeviceCategory] = [
        // Audio (LE Audio services, plus company-assigned ones)
        "184E": .audio, "184F": .audio, "1850": .audio, "1853": .audio, "1844": .audio, "1845": .audio,
        "FE2C": .audio,       // Google Fast Pair (mostly earbuds and speakers)
        "FE07": .audio,       // Sonos
        "FEBE": .audio,       // Bose
        // Sensors and health
        "181A": .sensor,      // Environmental Sensing
        "1809": .sensor,      // Health Thermometer
        "1810": .sensor,      // Blood Pressure
        "1808": .sensor,      // Glucose
        "181D": .sensor,      // Weight Scale
        "1816": .sensor, "1818": .sensor, "1826": .sensor,  // Cycling / fitness machine
        "FCD2": .sensor,      // BTHome (Home Assistant sensors)
        "FE95": .sensor,      // Xiaomi MiBeacon (sensors and gadgets)
        "FEAA": .tracker,     // Eddystone beacon
        // Trackers
        "FEED": .tracker, "FD84": .tracker,   // Tile
        "FD5A": .tracker, "FD69": .tracker,   // Samsung (SmartTag / SmartThings Find)
        "FD6F": .phoneOrWearable,  // Exposure Notification (phones)
        // Wearables
        "180D": .phoneOrWearable,  // Heart Rate
        "1814": .phoneOrWearable,  // Running Speed and Cadence
        "FEE0": .phoneOrWearable,  // Huami (Amazfit / Mi Band)
        "1812": .phoneOrWearable,  // HID (keyboards, remotes; closest bucket)
    ]

    /// Keywords in the *company name* (from the bundled SIG list) → category,
    /// only for companies that mostly make one kind of thing. Matching names
    /// rather than numbers keeps this table readable and hard to get wrong.
    static let companyHints: [(String, DeviceCategory)] = [
        ("bose", .audio), ("sonos", .audio), ("harman", .audio), ("sony", .audio), ("bang & olufsen", .audio),
        ("sennheiser", .audio), ("jabra", .audio), ("gn audio", .audio), ("gn hearing", .audio), ("skullcandy", .audio),
        ("signify", .lighting), ("nanoleaf", .lighting), ("lifx", .lighting), ("intellirocks", .lighting), ("govee", .lighting),
        ("ruuvi", .sensor), ("woan", .sensor), ("inkbird", .sensor), ("qingping", .sensor), ("aranet", .sensor), ("sensorpush", .sensor),
        ("tile, inc", .tracker), ("chipolo", .tracker),
        ("garmin", .phoneOrWearable), ("huami", .phoneOrWearable), ("fitbit", .phoneOrWearable), ("polar electro", .phoneOrWearable),
        ("samsung", .phoneOrWearable), ("google", .phoneOrWearable), ("xiaomi", .phoneOrWearable), ("oneplus", .phoneOrWearable),
        ("huawei", .phoneOrWearable), ("whoop", .phoneOrWearable), ("oura", .phoneOrWearable),
    ]

    /// Name keywords → category (checked against the lowercased name).
    static let nameHints: [(String, DeviceCategory)] = [
        ("airpods", .audio), ("beats", .audio), ("buds", .audio), ("speaker", .audio), ("soundbar", .audio),
        ("jbl", .audio), ("bose", .audio), ("sonos", .audio), ("headphone", .audio), ("wh-", .audio), ("wf-", .audio),
        ("bulb", .lighting), ("light", .lighting), ("lamp", .lighting), ("led", .lighting), ("ihoment", .lighting),
        ("govee", .lighting), ("hue", .lighting), ("strip", .lighting),
        ("thermo", .sensor), ("sensor", .sensor), ("gvh5", .sensor), ("govee_h5", .sensor), ("temp", .sensor), ("hygro", .sensor), ("ruuvi", .sensor),
        ("scale", .sensor), ("lywsd", .sensor), ("plant", .sensor),
        ("tile", .tracker), ("tag", .tracker), ("tracker", .tracker), ("airtag", .tracker),
        ("watch", .phoneOrWearable), ("band", .phoneOrWearable), ("iphone", .phoneOrWearable),
        ("pixel", .phoneOrWearable), ("galaxy", .phoneOrWearable), ("fitbit", .phoneOrWearable),
        ("ring", .phoneOrWearable), ("garmin", .phoneOrWearable),
    ]

    /// A sharper guess for Apple devices, from the Continuity message types in one broadcast.
    public static func guess(_ snapshot: AdvertisementSnapshot, peripheralName: String? = nil,
                             names: BluetoothNames = .bundled) -> DeviceCategory {
        if let messages = AppleContinuity.messages(in: snapshot.manufacturerData) {
            let types = Set(messages.map(\.type))
            if types.contains(0x12) { return .tracker }   // Find My (AirTags and other Find My items)
            if types.contains(0x07) { return .audio }     // AirPods / Beats
        }
        return guess(Fingerprint(snapshot: snapshot, peripheralName: peripheralName), names: names)
    }

    public static func guess(_ fingerprint: Fingerprint, names: BluetoothNames = .bundled) -> DeviceCategory {
        for uuid in fingerprint.serviceUUIDs + fingerprint.serviceDataKeys {
            if let category = services[UUIDNames.normalize(uuid)] { return category }
        }
        if let name = fingerprint.name?.lowercased() {
            for (hint, category) in nameHints where name.contains(hint) { return category }
        }
        if let company = fingerprint.companyID {
            if company == 0x004C {
                // Apple: almost everything is a phone, watch, Mac, AirPods or AirTag.
                // Without more to go on, "Phone/Wearable" is the most common case.
                return .phoneOrWearable
            }
            if let companyName = names.companyName(company)?.lowercased() {
                for (hint, category) in companyHints where companyName.contains(hint) { return category }
            }
        }
        return .unknown
    }
}
