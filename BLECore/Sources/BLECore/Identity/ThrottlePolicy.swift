import Foundation

/// Decides which received packets become stored sightings.
///
/// A busy house can produce hundreds of packets per second. Storing them all
/// would fill the phone, so a sighting is stored when the payload changed or
/// after a minimum interval, and those intervals are shorter for devices the
/// owner cares about.
///
/// Size estimate with the defaults: 40 unstarred devices, 4 of them with
/// constantly changing payloads → 4 × 2880 + 36 × 720 ≈ 37,000 rows/day,
/// roughly 5–6 MB/day. With the 7-day retention for unstarred devices that
/// settles around 40 MB.
public struct ThrottlePolicy: Sendable, Hashable {
    public struct Intervals: Sendable, Hashable {
        /// Store at least this often while the device is in range.
        public var heartbeat: TimeInterval
        /// Even when the payload changes, never store more often than this.
        public var changeFloor: TimeInterval

        public init(heartbeat: TimeInterval, changeFloor: TimeInterval) {
            self.heartbeat = heartbeat
            self.changeFloor = changeFloor
        }
    }

    public var unstarred = Intervals(heartbeat: 120, changeFloor: 30)
    public var starred = Intervals(heartbeat: 10, changeFloor: 2)
    public var openOnScreen = Intervals(heartbeat: 2, changeFloor: 1)

    public init() {}

    /// The longest gap between stored sightings of an in-range device.
    public var longestHeartbeat: TimeInterval { max(unstarred.heartbeat, starred.heartbeat, openOnScreen.heartbeat) }

    public struct LastStored: Sendable, Hashable {
        public var timestamp: Date
        public var payloadHash: String
        public init(timestamp: Date, payloadHash: String) {
            self.timestamp = timestamp
            self.payloadHash = payloadHash
        }
    }

    public func shouldStore(previous: LastStored?, payloadHash: String, now: Date,
                            isStarred: Bool, isOpenOnScreen: Bool) -> Bool {
        guard let previous else { return true }
        let intervals = isOpenOnScreen ? openOnScreen : (isStarred ? starred : unstarred)
        let elapsed = now.timeIntervalSince(previous.timestamp)
        if elapsed >= intervals.heartbeat { return true }
        return payloadHash != previous.payloadHash && elapsed >= intervals.changeFloor
    }
}

/// Rules for automatically removing data, so neighbours' devices and rotating
/// IDs do not pile up (and do not build a long location history).
public struct RetentionPolicy: Sendable, Hashable {
    /// Sightings of unstarred profiles older than this are deleted.
    public var unstarredSightingDays: Int = 7
    /// Profiles with fewer stored sightings than this ...
    public var briefSightingCount: Int = 5
    /// ... and not seen for this long are pruned (unless protected).
    public var briefProfileAge: TimeInterval = 24 * 3600

    public init() {}

    /// What the pruning rule needs to know about a profile.
    public struct ProfileFacts: Sendable, Hashable {
        public var isStarred: Bool
        public var sightingCount: Int
        public var lastSeen: Date
        /// Nickname, notes, category override, GATT snapshot, saved log,
        /// accepted address or merge record: anything the owner entered or
        /// the app read from the device.
        public var hasOwnerData: Bool

        public init(isStarred: Bool, sightingCount: Int, lastSeen: Date, hasOwnerData: Bool) {
            self.isStarred = isStarred
            self.sightingCount = sightingCount
            self.lastSeen = lastSeen
            self.hasOwnerData = hasOwnerData
        }
    }

    public func shouldPrune(_ facts: ProfileFacts, now: Date) -> Bool {
        !facts.isStarred && !facts.hasOwnerData && facts.sightingCount < briefSightingCount
            && now.timeIntervalSince(facts.lastSeen) > briefProfileAge
    }

    public func sightingCutoff(now: Date) -> Date {
        now.addingTimeInterval(-Double(unstarredSightingDays) * 24 * 3600)
    }
}
