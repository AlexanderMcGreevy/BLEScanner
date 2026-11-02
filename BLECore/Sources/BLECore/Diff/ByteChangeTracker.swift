import Foundation

/// Remembers the last few distinct payloads of one field (say, a device's
/// manufacturer data) and works out which byte positions change.
///
/// This is the main tool for reverse engineering a broadcast: a temperature
/// sensor might keep 10 bytes fixed and change only bytes 6 and 7, which is a
/// strong hint that bytes 6–7 hold the reading.
///
/// Consecutive identical payloads are skipped, so a device that repeats the
/// same packet 100 times does not push older, different payloads out of the window.
public struct ByteChangeTracker: Sendable, Hashable {
    public let capacity: Int
    public private(set) var payloads: [Data] = []

    public init(capacity: Int = 20) {
        self.capacity = max(2, capacity)
    }

    public mutating func add(_ data: Data) {
        guard payloads.last != data else { return }
        payloads.append(data)
        if payloads.count > capacity { payloads.removeFirst(payloads.count - capacity) }
    }

    public var analysis: ByteChangeAnalysis { ByteChangeAnalysis(payloads: payloads) }
}

public struct ByteChangeAnalysis: Sendable, Hashable {
    public struct Position: Sendable, Hashable, Identifiable {
        public var index: Int
        /// The byte in the newest payload, or nil if the newest payload is shorter.
        public var latest: UInt8?
        /// How many times this byte differed from the previous payload.
        public var changeCount: Int
        /// How many consecutive payload pairs we could compare at this position.
        public var comparisons: Int
        /// How many different values this position has had.
        public var distinctValues: Int
        /// False when some payloads were too short to contain this position.
        public var presentInAll: Bool

        public var id: Int { index }
        /// Changed at least once, or exists only in some payloads.
        public var isChanging: Bool { changeCount > 0 || !presentInAll }
        /// 0...1, how often it changes between payloads.
        public var changeRate: Double { comparisons == 0 ? 0 : Double(changeCount) / Double(comparisons) }
    }

    public var payloadCount: Int
    public var positions: [Position]
    /// True when the payloads were not all the same length.
    public var lengthVaries: Bool

    public var changingIndices: [Int] { positions.filter(\.isChanging).map(\.index) }

    public init(payloads: [Data]) {
        let arrays = payloads.map { [UInt8]($0) }
        let maxLength = arrays.map(\.count).max() ?? 0
        payloadCount = arrays.count
        lengthVaries = Set(arrays.map(\.count)).count > 1
        positions = (0..<maxLength).map { index in
            var changes = 0, comparisons = 0
            for (previous, next) in zip(arrays, arrays.dropFirst()) where index < previous.count && index < next.count {
                comparisons += 1
                if previous[index] != next[index] { changes += 1 }
            }
            let values = arrays.compactMap { index < $0.count ? $0[index] : nil }
            return Position(
                index: index,
                latest: arrays.last.flatMap { index < $0.count ? $0[index] : nil },
                changeCount: changes,
                comparisons: comparisons,
                distinctValues: Set(values).count,
                presentInAll: values.count == arrays.count
            )
        }
    }
}
