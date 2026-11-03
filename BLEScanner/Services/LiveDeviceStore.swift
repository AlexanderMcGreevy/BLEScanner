import BLECore
import Foundation
import Observation

struct RSSISample: Sendable, Hashable, Identifiable {
    var time: Date
    var rssi: Int
    var id: Date { time }
}

/// What the recorder hands the UI a few times per second for one peripheral ID:
/// the newest packet plus anything in between worth keeping.
struct LiveUpdate: Sendable {
    var latest: Discovery
    var packets: Int
    /// Distinct consecutive advertisements since the last update.
    var advertisements: [AdvertisementSnapshot]
    /// Sum of every packet's RSSI since the last update (for the average).
    var rssiTotal = 0
    /// The device (track) this peripheral ID belongs to; see `RotationLinker`.
    var trackID: UUID? = nil

    var averageRSSI: Int { packets > 0 ? Int((Double(rssiTotal) / Double(packets)).rounded()) : latest.rssi }
}

/// A device heard during this session, as shown in the Nearby list. A device
/// that changes its address keeps one row: `id` is its first peripheral ID and
/// `peripheralID` the one it uses now.
struct LiveDevice: Identifiable, Hashable {
    let id: UUID
    /// The iOS peripheral ID heard most recently (the one to connect to).
    var peripheralID: UUID
    /// Every peripheral ID this device has used this session, oldest first.
    var peripheralIDs: [UUID]
    var peripheralName: String?
    var advertisement: AdvertisementSnapshot
    var rssi: Int
    var firstSeen: Date
    var lastSeen: Date
    var packetCount: Int
    /// Last few minutes of signal strength, a few samples per second (each one the average of its packets).
    var rssiHistory: [RSSISample]
    /// Last distinct advertisements, oldest first (feeds the byte highlighter).
    var recentAdvertisements: [AdvertisementSnapshot]
    var badge: ProfileBadge?

    static let historyLength: TimeInterval = 300
    static let recentAdvertisementLimit = 30

    var name: String? { advertisement.localName ?? peripheralName }
    var displayName: String { DisplayName.make(nickname: badge?.nickname, name: name, companyID: advertisement.companyID) }
    var category: DeviceCategory { badge?.category ?? CategoryGuesser.guess(advertisement, peripheralName: peripheralName) }
    /// The profile was created in the last 10 minutes.
    var isNew: Bool { badge.map { Date().timeIntervalSince($0.firstSeen) < 600 } ?? true }
    var addressChanges: Int { peripheralIDs.count - 1 }

    /// Median of the last few seconds of signal, which jumps around much less than single packets.
    var smoothedRSSI: Double {
        let recent = rssiHistory.suffix(12).map(\.rssi).sorted()
        guard !recent.isEmpty else { return Double(rssi) }
        return Double(recent[recent.count / 2])
    }

    var estimatedMetres: Double { DistanceEstimator.metres(rssi: smoothedRSSI, txPower: advertisement.txPowerLevel) }
    var proximity: Proximity { DistanceEstimator.proximity(metres: estimatedMetres) }

    /// What kind of thing this is, for grouping look-alike devices without a name.
    var kind: String {
        if let apple = AppleContinuity.kind(of: advertisement.manufacturerData) { return apple }
        if let company = advertisement.companyID.flatMap(BluetoothNames.bundled.companyName) { return "\(company) devices" }
        if let service = advertisement.serviceUUIDs.first ?? advertisement.serviceData.keys.sorted().first {
            return "\(Labels.service(service)) devices"
        }
        return "Unidentified devices"
    }

    /// No name, no nickname, not starred: one of many look-alikes.
    var isAnonymous: Bool { name == nil && badge?.nickname == nil && !(badge?.isStarred ?? false) }
}

/// Live state for the UI, updated by the recorder at a coalesced rate.
@MainActor @Observable
final class LiveDeviceStore {
    /// Keyed by track ID (the device's first peripheral ID).
    private(set) var devices: [UUID: LiveDevice] = [:]
    /// Peripheral ID → track ID.
    private var trackByPeripheral: [UUID: UUID] = [:]
    /// Peripheral IDs that were folded into another device this session (for the "address changes" count).
    private(set) var addressChangesFollowed = 0

    func apply(_ updates: [LiveUpdate]) {
        // Oldest first, so a device that changed address ends up on its newest ID.
        for update in updates.sorted(by: { $0.latest.timestamp < $1.latest.timestamp }) {
            let d = update.latest
            let trackID = update.trackID ?? d.peripheralID
            trackByPeripheral[d.peripheralID] = trackID
            var device = devices[trackID] ?? LiveDevice(
                id: trackID, peripheralID: d.peripheralID, peripheralIDs: [], peripheralName: d.peripheralName,
                advertisement: d.advertisement, rssi: d.rssi, firstSeen: d.timestamp, lastSeen: d.timestamp, packetCount: 0,
                rssiHistory: [], recentAdvertisements: [])
            if !device.peripheralIDs.contains(d.peripheralID) {
                device.peripheralIDs.append(d.peripheralID)
                if device.peripheralIDs.count > 1 { addressChangesFollowed += 1 }
            }
            // The name often arrives in only some packets (the scan response), so keep the last one we saw.
            var advertisement = d.advertisement
            if advertisement.localName == nil { advertisement.localName = device.advertisement.localName }
            device.advertisement = advertisement
            device.peripheralID = d.peripheralID
            device.peripheralName = d.peripheralName ?? device.peripheralName
            device.rssi = d.rssi
            device.lastSeen = max(device.lastSeen, d.timestamp)
            device.packetCount += update.packets
            device.rssiHistory.append(RSSISample(time: d.timestamp, rssi: update.averageRSSI))
            let cutoff = d.timestamp.addingTimeInterval(-LiveDevice.historyLength)
            if let first = device.rssiHistory.firstIndex(where: { $0.time >= cutoff }), first > 0 {
                device.rssiHistory.removeFirst(first)
            }
            for snapshot in update.advertisements where device.recentAdvertisements.last != snapshot {
                device.recentAdvertisements.append(snapshot)
            }
            if device.recentAdvertisements.count > LiveDevice.recentAdvertisementLimit {
                device.recentAdvertisements.removeFirst(device.recentAdvertisements.count - LiveDevice.recentAdvertisementLimit)
            }
            devices[trackID] = device
        }
        removeStale(now: Date())
    }

    /// Badges arrive keyed by peripheral ID.
    func apply(badges: [UUID: ProfileBadge]) {
        for (peripheralID, badge) in badges {
            guard let trackID = trackByPeripheral[peripheralID], devices[trackID]?.badge != badge else { continue }
            devices[trackID]?.badge = badge
        }
    }

    /// Replaces every badge (after deletes and merges, some profiles are gone).
    func replaceBadges(_ badges: [UUID: ProfileBadge]) {
        for (trackID, device) in devices {
            let badge = badges[device.peripheralID] ?? device.peripheralIDs.lazy.compactMap { badges[$0] }.first
            if device.badge != badge { devices[trackID]?.badge = badge }
        }
    }

    /// A link was wrong: these peripheral IDs leave their row. Their next
    /// update starts a row of their own.
    func split(_ peripheralIDs: [UUID]) {
        let moving = Set(peripheralIDs)
        for id in peripheralIDs {
            guard let trackID = trackByPeripheral.removeValue(forKey: id), var device = devices[trackID] else { continue }
            device.peripheralIDs.removeAll { moving.contains($0) }
            if let last = device.peripheralIDs.last { device.peripheralID = last }
            addressChangesFollowed = max(0, addressChangesFollowed - 1)
            devices[trackID] = device
        }
    }

    func device(forPeripheral peripheralID: UUID) -> LiveDevice? {
        devices[trackByPeripheral[peripheralID] ?? peripheralID]
    }

    func devices(forProfile profileID: UUID) -> [LiveDevice] {
        devices.values.filter { $0.badge?.profileID == profileID }.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Forgets devices not heard for 10 minutes (their profiles stay in the database).
    private func removeStale(now: Date) {
        let cutoff = now.addingTimeInterval(-600)
        for (id, device) in devices where device.lastSeen < cutoff {
            devices[id] = nil
            device.peripheralIDs.forEach { trackByPeripheral[$0] = nil }
        }
    }
}
