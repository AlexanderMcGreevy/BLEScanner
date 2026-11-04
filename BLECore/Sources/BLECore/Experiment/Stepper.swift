import Foundation

/// Values for the stepper: a guided way to try one value after another,
/// one tap each. Nothing here sends anything or advances by itself.
public enum StepperMode: Sendable, Hashable {
    /// One byte counting up: start, start+1, … 0xFF.
    case countUp(from: UInt8)
    /// Values the owner typed.
    case list([Data])
    /// One bit set at a time: 01, 02, 04 … 80 (and on through each byte for wider values).
    case bitWalk(byteCount: Int)

    public var values: [Data] {
        switch self {
        case .countUp(let start): (Int(start)...0xFF).map { Data([UInt8($0)]) }
        case .list(let values): values.filter { !$0.isEmpty }
        case .bitWalk(let byteCount):
            (0..<max(1, byteCount) * 8).map { bit in
                var bytes = [UInt8](repeating: 0, count: max(1, byteCount))
                bytes[bit / 8] = UInt8(1 << (bit % 8))
                return Data(bytes)
            }
        }
    }
}

/// The state of one stepper session. Every send is one tap; a value that was
/// sent can't be sent again from here (no double-taps), and moving to another
/// value clears the "I understand" tick.
public struct StepperSession: Sendable {
    public let id = UUID()
    public let values: [Data]
    public private(set) var index = 0
    public private(set) var sent: Set<Int> = []
    public private(set) var acknowledged = false
    public private(set) var sendCount = 0
    public private(set) var isStopped = false

    public init(mode: StepperMode) {
        values = mode.values
    }

    public var current: Data? { values.indices.contains(index) ? values[index] : nil }
    public var currentWasSent: Bool { sent.contains(index) }

    public func canSend(needsAcknowledgement: Bool) -> Bool {
        !isStopped && current != nil && !currentWasSent && (!needsAcknowledgement || acknowledged)
    }

    public mutating func setAcknowledged(_ value: Bool) { acknowledged = value }

    /// Call when the owner taps Send and the write goes out. Returns false (and
    /// records nothing) when sending isn't allowed right now.
    @discardableResult
    public mutating func markSent(needsAcknowledgement: Bool) -> Bool {
        guard canSend(needsAcknowledgement: needsAcknowledgement) else { return false }
        sent.insert(index)
        sendCount += 1
        return true
    }

    public mutating func next() {
        guard index + 1 < values.count else { return }
        index += 1
        acknowledged = false
    }

    public mutating func back() {
        guard index > 0 else { return }
        index -= 1
        acknowledged = false
    }

    public mutating func stop() { isStopped = true }
}

// MARK: Official-app trace (Stage T)

/// One step of the device's own app's conversation, as captured.
public struct TraceStepValue: Sendable, Hashable, Codable, Identifiable {
    public enum Operation: String, Sendable, Hashable, Codable {
        case read, writeRequest, writeCommand, notification, indication, subscribe, discovery

        public var isWrite: Bool { self == .writeRequest || self == .writeCommand }
        public var writeType: WriteType? {
            switch self {
            case .writeRequest: .withResponse
            case .writeCommand: .withoutResponse
            default: nil
            }
        }
    }

    public var id: Int { index }
    public var index: Int
    public var timestamp: Date
    public var connectionID: Int
    public var operation: Operation
    public var handle: Int
    /// Nil when the capture didn't include the discovery that maps handles to UUIDs.
    public var target: CharacteristicRef?
    public var bytes: Data
    public var note: String

    public init(index: Int, timestamp: Date, connectionID: Int = 0, operation: Operation, handle: Int,
                target: CharacteristicRef?, bytes: Data, note: String = "") {
        self.index = index
        self.timestamp = timestamp
        self.connectionID = connectionID
        self.operation = operation
        self.handle = handle
        self.target = target
        self.bytes = bytes
        self.note = note
    }

    public var isUnmapped: Bool { target == nil }
}

public extension KnownCommands {
    /// Every write in a trace that is mapped to a characteristic.
    init(trace: [TraceStepValue]) {
        self.init(trace.compactMap { step in
            guard step.operation.isWrite, let target = step.target else { return nil }
            return KnownCommand(target: target, bytes: step.bytes, note: step.note, source: .capture)
        })
    }
}

/// Flags characteristics that received a long run of big writes in one
/// connection, which is what a firmware transfer looks like.
public enum BulkTransferDetector {
    public static let minimumRun = 50
    public static let minimumSize = 100

    public static func bulkTargets(in trace: [TraceStepValue]) -> Set<CharacteristicRef> {
        var result = Set<CharacteristicRef>()
        var runTarget: CharacteristicRef?, runConnection = -1, runLength = 0
        for step in trace.sorted(by: { $0.index < $1.index }) where step.operation.isWrite {
            guard let target = step.target else { runTarget = nil; runLength = 0; continue }
            if step.bytes.count >= minimumSize, target == runTarget, step.connectionID == runConnection {
                runLength += 1
            } else if step.bytes.count >= minimumSize {
                runTarget = target
                runConnection = step.connectionID
                runLength = 1
            } else {
                runTarget = nil
                runLength = 0
            }
            if runLength >= minimumRun, let runTarget { result.insert(runTarget) }
        }
        return result
    }
}

/// Follow-the-trace: walks the device's own app's steps in order, one tap per
/// step. Writes wait for the owner; a write error stops the walk.
public struct TraceFollower: Sendable {
    public enum StepState: Sendable, Hashable {
        case pending, done, skipped, failed(String)
    }

    public let steps: [TraceStepValue]
    public private(set) var position = 0
    public private(set) var states: [Int: StepState] = [:]
    public private(set) var isStopped = false

    public init(steps: [TraceStepValue]) {
        self.steps = steps.sorted { $0.index < $1.index }
    }

    public var current: TraceStepValue? { isStopped || position >= steps.count ? nil : steps[position] }
    public var isFinished: Bool { position >= steps.count }
    public var skippedCount: Int { states.values.filter { $0 == .skipped }.count }

    /// Whether the owner can send the current step (it must be a mapped write).
    public var canSendCurrent: Bool { current.map { $0.operation.isWrite && !$0.isUnmapped } ?? false }

    /// The owner tapped Next on a step that isn't a write (a read, subscribe or
    /// notification to watch for): mark it done and move on.
    public mutating func advancePastNonWrite() {
        guard let step = current, !step.operation.isWrite else { return }
        states[step.index] = .done
        position += 1
    }

    /// Records the result of sending the current write. An error stops the walk.
    public mutating func recordWrite(error: String?) {
        guard let step = current, step.operation.isWrite else { return }
        if let error {
            states[step.index] = .failed(error)
            isStopped = true
        } else {
            states[step.index] = .done
            position += 1
        }
    }

    /// Skips the current step, visibly.
    public mutating func skip() {
        guard let step = current else { return }
        states[step.index] = .skipped
        position += 1
    }

    public mutating func stop() { isStopped = true }
}
