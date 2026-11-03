import BLECore
import Foundation
import Observation

/// Loads and refreshes everything the detail screen shows for one profile.
@MainActor @Observable
final class DetailModel {
    let route: DeviceRoute
    private(set) var profileID: UUID?
    private(set) var detail: ProfileDetail?
    private(set) var history: ProfileHistory?
    private(set) var isMissing = false

    init(route: DeviceRoute) {
        self.route = route
        if case .profile(let id) = route { profileID = id }
    }

    /// Finds the profile (a device just seen may take a moment to get one), then
    /// refreshes the cheap parts every few seconds and the history less often.
    func run(app: AppModel) async {
        if profileID == nil, case .peripheral(let peripheralID) = route {
            for _ in 0..<40 where profileID == nil {
                profileID = try? await app.persistence.profileID(forPeripheral: peripheralID)
                if profileID == nil { try? await Task.sleep(for: .milliseconds(250)) }
            }
        }
        guard let profileID else {
            isMissing = true
            return
        }
        app.setOpenProfile(profileID)
        var lastHistoryLoad = Date.distantPast
        while !Task.isCancelled {
            await reloadDetail(app: app)
            if Date().timeIntervalSince(lastHistoryLoad) > 10 {
                history = try? await app.persistence.history(profileID)
                lastHistoryLoad = Date()
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func reloadDetail(app: AppModel) async {
        guard let profileID else { return }
        let fresh = try? await app.persistence.detail(profileID)
        if fresh == nil { isMissing = true }
        detail = fresh
    }

    func reloadHistory(app: AppModel) async {
        guard let profileID else { return }
        history = try? await app.persistence.history(profileID)
    }

    // MARK: Derived views of the data

    /// The newest live device for this profile (it may have several iOS IDs).
    func liveDevice(in store: LiveDeviceStore) -> LiveDevice? {
        if let profileID, let device = store.devices(forProfile: profileID).first { return device }
        if case .peripheral(let id) = route { return store.device(forPeripheral: id) }
        return nil
    }

    /// Recent distinct advertisements: stored ones first, then this session's live ones.
    func advertisements(live: LiveDevice?) -> [AdvertisementSnapshot] {
        var result: [AdvertisementSnapshot] = []
        for snapshot in (history?.recentAdvertisements ?? []) + (live?.recentAdvertisements ?? []) where result.last != snapshot {
            result.append(snapshot)
        }
        return result
    }

    /// One change tracker per byte field (manufacturer data, each service data entry).
    func trackers(live: LiveDevice?) -> [(field: String, tracker: ByteChangeTracker)] {
        var trackers: [String: ByteChangeTracker] = [:]
        for snapshot in advertisements(live: live) {
            if let data = snapshot.manufacturerData { trackers["Manufacturer data", default: ByteChangeTracker()].add(data) }
            for (uuid, data) in snapshot.serviceData { trackers["Service data \(uuid)", default: ByteChangeTracker()].add(data) }
        }
        return trackers.keys.sorted().map { ($0, trackers[$0]!) }
    }

    /// Address candidates not yet accepted or dismissed.
    func addressCandidates(live: LiveDevice?) -> [AddressCandidate] {
        guard let detail else { return [] }
        let snapshots = (history?.recentSightingAdvertisements ?? []) + (live?.recentAdvertisements ?? [])
        var candidates = AddressFinder.candidates(in: snapshots)
        if let gatt = detail.core.gattSnapshot {
            let companyName = detail.fingerprint.companyID.flatMap(BluetoothNames.bundled.companyName)
            for service in gatt.services {
                for characteristic in service.characteristics {
                    guard let value = characteristic.lastValue else { continue }
                    candidates += AddressFinder.candidates(inValue: value, field: "Characteristic \(characteristic.uuid)",
                                                           companyName: companyName, localName: detail.fingerprint.name)
                }
            }
        }
        let accepted = Set(detail.addresses.map(\.address))
        let dismissed = Set(detail.core.dismissedAddresses)
        return candidates.filter { !accepted.contains($0.display) && !dismissed.contains($0.display) }
    }
}
