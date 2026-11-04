import Foundation

/// Services (and a few characteristics) used to update a device's firmware
/// ("OTA" / "DFU"). Writing to these can leave a device permanently broken,
/// so they are blocked unless the owner turns on a separate setting.
///
/// Checked against vendor documentation and SDK sources in November 2026;
/// see Resources/README.md for where each one comes from. Extend freely.
public enum FirmwareBlocklist {
    public struct Entry: Sendable, Hashable {
        public var uuid: String
        public var name: String
    }

    public static let services: [Entry] = [
        Entry(uuid: "FE59", name: "Nordic Secure DFU"),
        Entry(uuid: "00001530-1212-EFDE-1523-785FEABCD123", name: "Nordic legacy DFU"),
        Entry(uuid: "F000FFC0-0451-4000-B000-000000000000", name: "Texas Instruments OAD"),
        Entry(uuid: "1D14D6EE-FD63-4FA1-BFA4-8F47B42119F0", name: "Silicon Labs OTA"),
        Entry(uuid: "FEF5", name: "Dialog / Renesas SUOTA"),
        Entry(uuid: "FE9E", name: "Dialog / Renesas SUOTA"),
        Entry(uuid: "8018", name: "Espressif BLE OTA"),
    ]

    /// Firmware characteristics that some devices put inside other services.
    public static let characteristics: [Entry] = [
        Entry(uuid: "8EC90001-F315-4F60-9FB8-838830DAEA50", name: "Nordic Secure DFU control point"),
        Entry(uuid: "8EC90002-F315-4F60-9FB8-838830DAEA50", name: "Nordic Secure DFU packet"),
        Entry(uuid: "8EC90003-F315-4F60-9FB8-838830DAEA50", name: "Nordic buttonless DFU (with bonds)"),
        Entry(uuid: "8EC90004-F315-4F60-9FB8-838830DAEA50", name: "Nordic buttonless DFU"),
        Entry(uuid: "00001531-1212-EFDE-1523-785FEABCD123", name: "Nordic legacy DFU control point"),
        Entry(uuid: "00001532-1212-EFDE-1523-785FEABCD123", name: "Nordic legacy DFU packet"),
        Entry(uuid: "F7BF3564-FB6D-4E53-88A4-5E37E0326063", name: "Silicon Labs OTA control"),
        Entry(uuid: "984227F3-34FC-4045-A5D0-2C581F81A153", name: "Silicon Labs OTA data"),
        Entry(uuid: "F000FFC1-0451-4000-B000-000000000000", name: "Texas Instruments OAD image identify"),
        Entry(uuid: "F000FFC2-0451-4000-B000-000000000000", name: "Texas Instruments OAD image block"),
        Entry(uuid: "8020", name: "Espressif BLE OTA firmware"),
    ]

    /// The firmware-update entry this characteristic falls under, if any.
    public static func match(_ ref: CharacteristicRef) -> Entry? {
        let service = UUIDNames.normalize(ref.serviceUUID), characteristic = UUIDNames.normalize(ref.characteristicUUID)
        return services.first { UUIDNames.normalize($0.uuid) == service }
            ?? characteristics.first { UUIDNames.normalize($0.uuid) == characteristic }
    }
}

/// A command known to be one the device's own app sends: from a capture of
/// that app (Stage T) or typed in by the owner (for example from Wireshark).
public struct KnownCommand: Sendable, Hashable, Codable, Identifiable {
    public enum Source: String, Sendable, Hashable, Codable {
        case capture
        case enteredByHand
    }

    public var id: UUID
    public var target: CharacteristicRef
    public var bytes: Data
    public var note: String
    public var source: Source

    public init(id: UUID = UUID(), target: CharacteristicRef, bytes: Data, note: String = "", source: Source = .enteredByHand) {
        self.id = id
        self.target = target
        self.bytes = bytes
        self.note = note
        self.source = source
    }
}

/// The known commands for one device, as the risk classifier sees them.
public struct KnownCommands: Sendable, Hashable {
    public var commands: [KnownCommand]
    public init(_ commands: [KnownCommand] = []) { self.commands = commands }

    public func written(to target: CharacteristicRef) -> [KnownCommand] { commands.filter { $0.target == target } }
}

/// How much evidence there is about a write, most worrying first. This is
/// never a promise of safety: nothing can know what an unknown value does.
public enum WriteRiskLevel: Int, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case blocked
    case suspicious
    case neverSeen
    case newValue
    case seenExactly

    public static func < (a: WriteRiskLevel, b: WriteRiskLevel) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .blocked: "Blocked: firmware update"
        case .suspicious: "Suspicious"
        case .neverSeen: "Never seen"
        case .newValue: "New value on a known characteristic"
        case .seenExactly: "Seen exactly"
        }
    }

    /// What the label means, worded so it never reads as "safe".
    public var meaning: String {
        switch self {
        case .blocked: "This looks like a firmware-update channel. A wrong write here can permanently break the device."
        case .suspicious: "The characteristic's name suggests it could reset, erase or reprogram something."
        case .neverSeen: "There's no evidence about this write either way, so the risk is unknown."
        case .newValue: "The device's own app writes here, but never these bytes."
        case .seenExactly: "The device's own app sent exactly these bytes here. Lower risk, not no risk: that app may itself send resets."
        }
    }

    /// Needs the "I understand nobody has shown this is safe" tick-box.
    public var needsAcknowledgement: Bool { self <= .neverSeen }
}

public struct WriteRiskAssessment: Sendable, Hashable, Codable {
    public var level: WriteRiskLevel
    /// Why the level is what it is.
    public var reasons: [String]
    /// Evidence that points the other way (shown, but never lowers the level).
    public var reassurance: [String]
    public var firmwareEntry: String?

    public var needsAcknowledgement: Bool { level.needsAcknowledgement }
}

/// Works out the write-risk label from what is known. Pure, so it's table-tested.
public enum WriteRiskClassifier {
    /// Words in a characteristic's name or description that make a write suspicious.
    public static let riskyWords = ["ota", "dfu", "firmware", "update", "upgrade", "bootloader", "erase", "factory",
                                    "reset", "reboot", "calibrat", "secur", "key", "flash", "format", "wipe"]

    /// - Parameters:
    ///   - name: the Bluetooth SIG name of the characteristic, if any.
    ///   - userDescription: the device's own description of it (descriptor 2901), if it gave one.
    ///   - bulkTransfers: characteristics a capture showed receiving long runs of big writes.
    public static func assess(target: CharacteristicRef, bytes: Data, name: String?, userDescription: String?,
                              knownCommands: KnownCommands, bulkTransfers: Set<CharacteristicRef> = []) -> WriteRiskAssessment {
        var reasons: [String] = [], reassurance: [String] = []
        var candidates: [WriteRiskLevel] = []

        let firmware = FirmwareBlocklist.match(target)
        if let firmware {
            candidates.append(.blocked)
            reasons.append("Part of \(firmware.name), a firmware-update channel.")
        }
        if bulkTransfers.contains(target) {
            candidates.append(.blocked)
            reasons.append("The device's own app sent it a long run of large writes, which looks like a firmware transfer.")
        }

        let words = [name, userDescription].compactMap { $0?.lowercased() }
        if let word = riskyWords.first(where: { word in words.contains { containsWord($0, word) } }) {
            candidates.append(.suspicious)
            reasons.append("Its name or description contains “\(word)”.")
        }

        let known = knownCommands.written(to: target)
        if known.contains(where: { $0.bytes == bytes }) {
            candidates.append(.seenExactly)
            reassurance.append("The device's own app has sent this exact value here.")
        } else if !known.isEmpty {
            candidates.append(.newValue)
            reasons.append("The device's own app writes here, but never these bytes.")
        } else {
            candidates.append(.neverSeen)
            reasons.append(knownCommands.commands.isEmpty
                           ? "No reference trace or known commands for this device, so the risk is unknown."
                           : "The device's own app was never seen writing to this characteristic.")
        }
        let level = candidates.min()!
        return WriteRiskAssessment(level: level, reasons: reasons, reassurance: level == .seenExactly ? [] : reassurance,
                                   firmwareEntry: firmware?.name)
    }

    /// "key" should match "key" and "keys" but not "keyboard"; longer words match as prefixes ("calibrat").
    static func containsWord(_ text: String, _ word: String) -> Bool {
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if word.count <= 3 { return tokens.contains { $0 == word || $0 == word + "s" } }
        return tokens.contains { $0.hasPrefix(word) } || text.contains(word)
    }
}
