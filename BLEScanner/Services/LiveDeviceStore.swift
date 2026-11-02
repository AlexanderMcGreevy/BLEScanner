import BLECore
import Foundation
import Observation

struct RSSISample: Sendable, Hashable, Identifiable {
    var time: Date
    var rssi: Int
    var id: Date { time }
}

/// What the recorder hands the UI a few times per second for one device:
/// the newest packet plus anything in between worth keeping.
struct LiveUpdate: Sendable {
    var latest: Discovery
    var packets: Int
    /// Distinct consecutive advertisements since the last update.
    var advertisements: [AdvertisementSnapshot]
}

/// A device heard during this session, as shown in the Nearby list.
struct LiveDevice: Identifiable, Hashable {
    let id: UUID   // the iOS peripheral ID
    var peripheralName: String?
    var advertisement: AdvertisementSnapshot
    var rssi: Int
    var firstSeen: Date
    var lastSeen: Date
    var packetCount: Int
    /// Last few minutes of signal strength, a few samples per second.
    var rssiHistory: [RSSISample]
    /// Last distinct advertisements, oldest first (feeds the byte highlighter).
    var recentAdvertisements: [AdvertisementSnapshot]
    var badge: ProfileBadge?

    static let historyLength: TimeInterval = 300
    static let recentAdvertisementLimit = 30

    var name: String? { advertisement.localName ?? peripheralName }
    var displayName: String { DisplayName.make(nickname: badge?.nickname, name: name, companyID: advertisement.companyID) }
    var category: DeviceCategory { badge?.category ?? CategoryGuesser.guess(Fingerprint(snapshot: advertisement, peripheralName: peripheralName)) }
    /// The profile was created in the last 10 minutes.
    var isNew: Bool { badge.map { Date().timeIntervalSince($0.firstSeen) < 600 } ?? true }
}

/// Live state for the UI, updated by the recorder at a coalesced rate.
@MainActor @Observable
final class LiveDeviceStore {
    private(set) var devices: [UUID: LiveDevice] = [:]

    func apply(_ updates: [LiveUpdate]) {
        for update in updates {
            let d = update.latest
            var device = devices[d.peripheralID] ?? LiveDevice(
                id: d.peripheralID, peripheralName: d.peripheralName, advertisement: d.advertisement, rssi: d.rssi,
                firstSeen: d.timestamp, lastSeen: d.timestamp, packetCount: 0, rssiHistory: [], recentAdvertisements: [])
            // The name often arrives in only some packets (the scan response), so keep the last one we saw.
            var advertisement = d.advertisement
            if advertisement.localName == nil { advertisement.localName = device.advertisement.localName }
            device.advertisement = advertisement
            device.peripheralName = d.peripheralName ?? device.peripheralName
            device.rssi = d.rssi
            device.lastSeen = d.timestamp
            device.packetCount += update.packets
            device.rssiHistory.append(RSSISample(time: d.timestamp, rssi: d.rssi))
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
            devices[d.peripheralID] = device
        }
        removeStale(now: Date())
    }

    func apply(badges: [UUID: ProfileBadge]) {
        for (peripheralID, badge) in badges where devices[peripheralID]?.badge != badge {
            devices[peripheralID]?.badge = badge
        }
    }

    /// Replaces every badge (after deletes and merges, some profiles are gone).
    func replaceBadges(_ badges: [UUID: ProfileBadge]) {
        for id in devices.keys where devices[id]?.badge != badges[id] {
            devices[id]?.badge = badges[id]
        }
    }

    func devices(forProfile profileID: UUID) -> [LiveDevice] {
        devices.values.filter { $0.badge?.profileID == profileID }.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Forgets devices not heard for 10 minutes (their profiles stay in the database).
    private func removeStale(now: Date) {
        let cutoff = now.addingTimeInterval(-600)
        for (id, device) in devices where device.lastSeen < cutoff { devices[id] = nil }
    }
}
