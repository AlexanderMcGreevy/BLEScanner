import Foundation

/// Every readable value on a connected device at one moment. Comparing two
/// shows what changed, for example when a button on the device was pressed.
public struct ValueSnapshot: Sendable, Hashable, Codable, Identifiable {
    public enum Label: String, Sendable, Hashable, Codable {
        case manual
        case beforeWrite
        case afterWrite
        case beforeButton
        case afterButton

        public var title: String {
            switch self {
            case .manual: "Snapshot"
            case .beforeWrite: "Before write"
            case .afterWrite: "After write"
            case .beforeButton: "Before button press"
            case .afterButton: "After button press"
            }
        }
    }

    public struct Value: Sendable, Hashable, Codable {
        public var target: CharacteristicRef
        public var data: Data?
        /// Why it couldn't be read, if it couldn't.
        public var error: String?

        public init(target: CharacteristicRef, data: Data?, error: String? = nil) {
            self.target = target
            self.data = data
            self.error = error
        }
    }

    public var id: UUID
    public var takenAt: Date
    public var label: Label
    public var peripheralID: UUID
    public var values: [Value]
    /// Characteristics that had notifications turned on at that moment.
    public var subscribed: [CharacteristicRef]
    /// Notifications that arrived since the previous snapshot in a pair (button-press mode).
    public var notifications: [ObservedNotification]
    public var experimentID: UUID?

    public init(id: UUID = UUID(), takenAt: Date, label: Label, peripheralID: UUID, values: [Value],
                subscribed: [CharacteristicRef] = [], notifications: [ObservedNotification] = [], experimentID: UUID? = nil) {
        self.id = id
        self.takenAt = takenAt
        self.label = label
        self.peripheralID = peripheralID
        self.values = values
        self.subscribed = subscribed
        self.notifications = notifications
        self.experimentID = experimentID
    }

    public var readableCount: Int { values.filter { $0.data != nil }.count }
}

/// A notification seen during an experiment or between two snapshots.
public struct ObservedNotification: Sendable, Hashable, Codable {
    public var target: CharacteristicRef
    public var timestamp: Date
    public var value: Data

    public init(target: CharacteristicRef, timestamp: Date, value: Data) {
        self.target = target
        self.timestamp = timestamp
        self.value = value
    }
}

public enum SnapshotComparison {
    public struct Change: Sendable, Hashable, Identifiable {
        public var target: CharacteristicRef
        public var before: Data?
        public var after: Data?
        /// Byte positions that differ (positions past the shorter value count as changed).
        public var changedIndices: Set<Int>
        public var id: CharacteristicRef { target }

        public var summary: String {
            switch (before, after) {
            case (nil, .some): "Now readable"
            case (.some, nil): "No longer readable"
            default:
                if before?.count != after?.count { "Length changed (\(before?.count ?? 0) → \(after?.count ?? 0) bytes)" }
                else { changedIndices.count == 1 ? "1 byte changed" : "\(changedIndices.count) bytes changed" }
            }
        }
    }

    /// Only the characteristics whose value differs.
    public static func compare(_ a: ValueSnapshot, _ b: ValueSnapshot) -> [Change] {
        let before = Dictionary(a.values.map { ($0.target, $0.data) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(b.values.map { ($0.target, $0.data) }, uniquingKeysWith: { first, _ in first })
        var changes: [Change] = []
        for target in Set(before.keys).union(after.keys).sorted() {
            let old = before[target] ?? nil, new = after[target] ?? nil
            guard old != new else { continue }
            changes.append(Change(target: target, before: old, after: new, changedIndices: changedBytes(old, new)))
        }
        return changes
    }

    public static func changedBytes(_ a: Data?, _ b: Data?) -> Set<Int> {
        let x = [UInt8](a ?? Data()), y = [UInt8](b ?? Data())
        var result = Set<Int>()
        for index in 0..<max(x.count, y.count) where index >= x.count || index >= y.count || x[index] != y[index] {
            result.insert(index)
        }
        return result
    }
}

/// One journal entry: a write that was sent to a device, and what happened.
public struct ExperimentRecord: Sendable, Hashable, Codable, Identifiable {
    public enum Tag: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        case nothingHappened = "Nothing happened"
        case screenChanged = "Screen changed"
        case sound = "Sound"
        case motion = "Motion"
        case deviceError = "Error from device"
        case other = "Other"
        public var id: String { rawValue }
    }

    public struct Outcome: Sendable, Hashable, Codable {
        public var succeeded: Bool
        /// True when the device confirmed (write with response).
        public var confirmed: Bool
        public var errorDomain: String?
        public var errorCode: Int?
        public var errorMessage: String?

        public init(succeeded: Bool, confirmed: Bool, errorDomain: String? = nil, errorCode: Int? = nil, errorMessage: String? = nil) {
            self.succeeded = succeeded
            self.confirmed = confirmed
            self.errorDomain = errorDomain
            self.errorCode = errorCode
            self.errorMessage = errorMessage
        }

        public var explanation: DeviceErrorExplainer.Explanation? {
            guard let errorDomain, let errorCode else { return nil }
            return DeviceErrorExplainer.explain(domain: errorDomain, code: errorCode)
        }

        public var title: String {
            if succeeded { return confirmed ? "Device confirmed the write" : "Sent (no confirmation for this write type)" }
            return explanation?.name ?? errorMessage ?? "Failed"
        }
    }

    public var id: UUID
    public var peripheralID: UUID
    public var timestamp: Date
    public var target: CharacteristicRef
    public var bytes: Data
    public var writeType: WriteType
    public var outcome: Outcome
    public var risk: WriteRiskAssessment
    public var acknowledgedUnknownRisk: Bool
    /// The value read back just before and just after (if the characteristic is readable).
    public var before: Data?
    public var after: Data?
    public var notificationsAfter: [ObservedNotification]
    public var beforeSnapshotID: UUID?
    public var afterSnapshotID: UUID?
    public var tags: [Tag]
    public var note: String
    public var stepperSessionID: UUID?

    public init(id: UUID = UUID(), peripheralID: UUID, timestamp: Date, target: CharacteristicRef, bytes: Data,
                writeType: WriteType, outcome: Outcome, risk: WriteRiskAssessment, acknowledgedUnknownRisk: Bool,
                before: Data? = nil, after: Data? = nil, notificationsAfter: [ObservedNotification] = [],
                beforeSnapshotID: UUID? = nil, afterSnapshotID: UUID? = nil, tags: [Tag] = [], note: String = "",
                stepperSessionID: UUID? = nil) {
        self.id = id
        self.peripheralID = peripheralID
        self.timestamp = timestamp
        self.target = target
        self.bytes = bytes
        self.writeType = writeType
        self.outcome = outcome
        self.risk = risk
        self.acknowledgedUnknownRisk = acknowledgedUnknownRisk
        self.before = before
        self.after = after
        self.notificationsAfter = notificationsAfter
        self.beforeSnapshotID = beforeSnapshotID
        self.afterSnapshotID = afterSnapshotID
        self.tags = tags
        self.note = note
        self.stepperSessionID = stepperSessionID
    }
}
