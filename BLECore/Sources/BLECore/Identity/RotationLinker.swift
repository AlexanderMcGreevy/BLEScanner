import Foundation

/// The parts of a broadcast that stay the same when a device changes its
/// address, so the old and new address can be recognised as one device.
///
/// Phones, AirPods, watches, laptops and many trackers switch to a new random
/// address every 15 minutes or so (on purpose, for privacy). iOS shows each new
/// address as a brand-new peripheral ID. The *content* changes too (Apple
/// rotates the bytes along with the address), but its layout does not: which
/// message types, which services, how long the fields are.
public enum RotationShape {
    public static func key(of snapshot: AdvertisementSnapshot, peripheralName: String? = nil) -> String {
        var parts: [String] = []
        if let name = snapshot.localName ?? peripheralName, !name.isEmpty { parts.append("n=" + name.lowercased()) }
        if let messages = AppleContinuity.messages(in: snapshot.manufacturerData) {
            // Apple: the message types (not their bytes, which rotate; not all lengths, which vary a little).
            parts.append("apple=" + messages.map { String(format: "%02X", $0.type) }.joined(separator: "."))
        } else if let data = snapshot.manufacturerData, let company = snapshot.companyID {
            let firstByte = data.count > 2 ? String(format: "%02X", [UInt8](data)[2]) : "-"
            parts.append(String(format: "m=%04X/%d/", company, data.count) + firstByte)
        }
        let services = Set(snapshot.serviceUUIDs + snapshot.overflowServiceUUIDs).sorted()
        if !services.isEmpty { parts.append("s=" + services.joined(separator: ",")) }
        if !snapshot.serviceData.isEmpty {
            parts.append("d=" + snapshot.serviceData.keys.sorted().map { "\($0)/\(snapshot.serviceData[$0]!.count)" }.joined(separator: ","))
        }
        if let connectable = snapshot.isConnectable { parts.append(connectable ? "c" : "nc") }
        return parts.joined(separator: ";")
    }
}

/// Follows devices across address changes.
///
/// When a peripheral ID appears that looks like one that has just gone quiet
/// (same broadcast shape, similar signal strength, the old one silent from the
/// moment the new one started), it is treated as the same device: both get the
/// same *track* ID (the first peripheral ID of the chain).
///
/// It is a guess, so it is careful:
/// - A new ID waits `decisionDelay` before being linked, to see whether the old
///   one is in fact still talking (then they are two devices side by side).
/// - If two quiet IDs fit about equally well (a crowd of identical phones), it
///   does not guess; the new ID becomes a device of its own.
/// - If the old ID is heard again soon after a link, the link is undone (`.split`).
public struct RotationLinker: Sendable {
    public struct Settings: Sendable, Hashable {
        /// When false, every peripheral ID is its own device (the old behaviour).
        public var isEnabled = true
        /// How long a new ID waits before it is linked or declared new.
        public var decisionDelay: TimeInterval = 3
        /// The old ID's last packet must be at most this long before the new ID's first.
        public var handoffWindow: TimeInterval = 10
        /// The old ID may still be heard this long after the new one starts (packets in flight).
        public var overlapGrace: TimeInterval = 0.75
        /// Largest signal-strength difference (dB) between old and new.
        public var rssiTolerance: Double = 12
        /// With several candidates, the best must beat the next by this much (score points, ≈ dB).
        public var clearMargin: Double = 6
        /// If the old ID speaks again within this long after a link, the link is undone.
        public var unlinkWindow: TimeInterval = 60
        /// IDs not heard for this long are forgotten.
        public var forgetAfter: TimeInterval = 20 * 60

        public init() {}
    }

    public enum Event: Sendable, Hashable {
        /// A peripheral ID now belongs to a track. `linkedFrom` is the ID it took over from, if any.
        case assigned(peripheralID: UUID, trackID: UUID, linkedFrom: UUID?)
        /// A link turned out wrong: these IDs (the wrongly linked one and any that
        /// followed it) leave `fromTrack` and become track `peripheralIDs[0]`.
        case split(peripheralIDs: [UUID], fromTrack: UUID)
    }

    struct Entry: Sendable {
        var trackID: UUID?
        var shapes: Set<String>
        var firstSeen: Date
        var lastSeen: Date
        var rssi: Double
        var linkedFrom: UUID?
        var successor: UUID?
        var successorStarted: Date?
    }

    public var settings: Settings
    private(set) var entries: [UUID: Entry] = [:]
    private var undecided: Set<UUID> = []
    private var lastForget = Date.distantPast

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// The track a peripheral ID belongs to, or nil while it is still being decided.
    public func trackID(of peripheralID: UUID) -> UUID? { entries[peripheralID]?.trackID }

    public func isUndecided(_ peripheralID: UUID) -> Bool { undecided.contains(peripheralID) }

    /// Every peripheral ID in a track, oldest first.
    public func peripheralIDs(inTrack trackID: UUID) -> [UUID] {
        entries.filter { $0.value.trackID == trackID }.sorted { $0.value.firstSeen < $1.value.firstSeen }.map(\.key)
    }

    /// Feeds one packet. Returns decisions made because of it (or because time passed).
    public mutating func observe(peripheralID: UUID, shape: String, rssi: Int, at now: Date) -> [Event] {
        var events = tick(now: now)
        let rssi = Double(rssi)
        if var entry = entries[peripheralID] {
            entry.lastSeen = max(entry.lastSeen, now)
            entry.rssi = entry.rssi * 0.7 + rssi * 0.3
            if entry.shapes.count < 8 { entry.shapes.insert(shape) }
            entries[peripheralID] = entry
            if let successor = entry.successor, let started = entry.successorStarted,
               now > started.addingTimeInterval(settings.overlapGrace),
               now < started.addingTimeInterval(settings.unlinkWindow) {
                // Still talking after "handing over": the successor is a different device.
                events.append(split(successor, from: peripheralID))
            }
            return events
        }

        entries[peripheralID] = Entry(trackID: nil, shapes: [shape], firstSeen: now, lastSeen: now, rssi: rssi)
        if settings.isEnabled, !candidates(for: peripheralID, at: now, final: false).isEmpty {
            undecided.insert(peripheralID)
        } else {
            entries[peripheralID]?.trackID = peripheralID
            events.append(.assigned(peripheralID: peripheralID, trackID: peripheralID, linkedFrom: nil))
        }
        return events
    }

    /// Makes decisions that are due and forgets old IDs. Call now and then even without packets.
    public mutating func tick(now: Date) -> [Event] {
        var events: [Event] = []
        for id in undecided.sorted(by: { entries[$0]!.firstSeen < entries[$1]!.firstSeen })
        where now >= entries[id]!.firstSeen.addingTimeInterval(settings.decisionDelay) {
            events.append(decide(id, at: now))
        }
        if now.timeIntervalSince(lastForget) > 60 {
            lastForget = now
            let cutoff = now.addingTimeInterval(-settings.forgetAfter)
            for (id, entry) in entries where entry.lastSeen < cutoff && !undecided.contains(id) { entries[id] = nil }
        }
        return events
    }

    /// Decides every waiting ID now (when scanning stops, so nothing is left hanging).
    public mutating func decideAll(now: Date) -> [Event] {
        undecided.sorted { entries[$0]!.firstSeen < entries[$1]!.firstSeen }.map { decide($0, at: now) }
    }

    private mutating func decide(_ id: UUID, at now: Date) -> Event {
        undecided.remove(id)
        let ranked = candidates(for: id, at: now, final: true)
        let clearWinner = ranked.count == 1 || (ranked.count > 1 && ranked[1].score - ranked[0].score >= settings.clearMargin)
        guard let best = ranked.first, clearWinner, let trackID = entries[best.id]?.trackID else {
            entries[id]?.trackID = id
            return .assigned(peripheralID: id, trackID: id, linkedFrom: nil)
        }
        entries[id]?.trackID = trackID
        entries[id]?.linkedFrom = best.id
        entries[best.id]?.successor = id
        let started = entries[id]?.firstSeen
        entries[best.id]?.successorStarted = started
        return .assigned(peripheralID: id, trackID: trackID, linkedFrom: best.id)
    }

    /// Quiet IDs the new one could be taking over from, best first (lower score is better).
    /// Before the final decision only the cheap conditions are checked.
    private func candidates(for id: UUID, at now: Date, final: Bool) -> [(id: UUID, score: Double)] {
        guard let new = entries[id] else { return [] }
        var result: [(id: UUID, score: Double)] = []
        for (otherID, old) in entries where otherID != id {
            guard old.trackID != nil, old.successor == nil, old.firstSeen < new.firstSeen,
                  !old.shapes.isDisjoint(with: new.shapes),
                  old.lastSeen >= new.firstSeen.addingTimeInterval(-settings.handoffWindow)
            else { continue }
            let rssiGap = abs(old.rssi - new.rssi)
            guard rssiGap <= settings.rssiTolerance else { continue }
            if final {
                // The old one must have stopped when the new one started.
                guard old.lastSeen <= new.firstSeen.addingTimeInterval(settings.overlapGrace) else { continue }
            }
            let silence = max(0, new.firstSeen.timeIntervalSince(old.lastSeen))
            result.append((otherID, rssiGap + silence * 0.5))
        }
        return result.sorted { ($0.score, $0.id.uuidString) < ($1.score, $1.id.uuidString) }
    }

    /// Undoes the link into `successor` (and moves everything that followed it into its own track).
    private mutating func split(_ successor: UUID, from previous: UUID) -> Event {
        let fromTrack = entries[successor]?.trackID ?? successor
        entries[previous]?.successor = nil
        entries[previous]?.successorStarted = nil
        entries[successor]?.linkedFrom = nil
        var moved: [UUID] = []
        var next: UUID? = successor
        while let id = next, entries[id] != nil {
            entries[id]?.trackID = successor
            moved.append(id)
            next = entries[id]?.successor
        }
        return .split(peripheralIDs: moved, fromTrack: fromTrack)
    }
}
