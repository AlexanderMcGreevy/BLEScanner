import BLECore
import Foundation

/// Sits between the scanner and everything else. For every packet it:
/// - collects it for the UI, which it updates a few times per second (not per packet);
/// - decides, with `ThrottlePolicy`, whether it becomes a stored sighting;
/// - writes stored sightings to the database in batches every 1.5 seconds.
actor SightingRecorder {
    private let persistence: Persistence
    private let live: LiveDeviceStore
    private let location: LocationProvider?
    let policy: ThrottlePolicy

    private var lastStored: [UUID: ThrottlePolicy.LastStored] = [:]
    private var badges: [UUID: ProfileBadge] = [:]
    private var pending: [PendingSighting] = []
    private var uiBuffer: [UUID: LiveUpdate] = [:]
    private var openProfileID: UUID?
    private var sessionID: UUID?
    private var lastSessionTouch = Date.distantPast
    private var tasks: [Task<Void, Never>] = []

    static let uiInterval: Duration = .milliseconds(250)
    static let databaseInterval: Duration = .milliseconds(1500)

    init(persistence: Persistence, live: LiveDeviceStore, location: LocationProvider?, policy: ThrottlePolicy = ThrottlePolicy()) {
        self.persistence = persistence
        self.live = live
        self.location = location
        self.policy = policy
    }

    /// Starts consuming packets and opens a scan session.
    func start(_ discoveries: AsyncStream<Discovery>) async {
        await stop()
        let now = Date()
        sessionID = try? await persistence.beginScanSession(at: now)
        lastSessionTouch = now
        tasks = [
            Task { for await discovery in discoveries { self.handle(discovery) } },
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.uiInterval)
                    await self.flushUI()
                }
            },
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.databaseInterval)
                    await self.flushDatabase()
                }
            },
        ]
    }

    /// Stops, writes anything pending and closes the scan session.
    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        await flushUI()
        await flushDatabase()
        if let sessionID { try? await persistence.touchScanSession(sessionID, at: Date()) }
        sessionID = nil
    }

    /// The device open on screen gets stored more often.
    func setOpenProfile(_ profileID: UUID?) {
        openProfileID = profileID
    }

    /// Re-reads every badge, after the owner starred, renamed, merged or deleted something.
    func refreshBadges() async {
        guard let fresh = try? await persistence.badges(for: Array(lastStored.keys)) else { return }
        badges = fresh
        await live.replaceBadges(fresh)
    }

    func handle(_ discovery: Discovery) {
        var update = uiBuffer[discovery.peripheralID] ?? LiveUpdate(latest: discovery, packets: 0, advertisements: [])
        update.latest = discovery
        update.packets += 1
        if update.advertisements.last != discovery.advertisement, update.advertisements.count < 20 {
            update.advertisements.append(discovery.advertisement)
        }
        uiBuffer[discovery.peripheralID] = update

        let badge = badges[discovery.peripheralID]
        let hash = discovery.advertisement.payloadHash
        let isOpen = openProfileID != nil && badge?.profileID == openProfileID
        if policy.shouldStore(previous: lastStored[discovery.peripheralID], payloadHash: hash, now: discovery.timestamp,
                              isStarred: badge?.isStarred ?? false, isOpenOnScreen: isOpen) {
            pending.append(PendingSighting(peripheralID: discovery.peripheralID, peripheralName: discovery.peripheralName,
                                           timestamp: discovery.timestamp, rssi: discovery.rssi,
                                           advertisement: discovery.advertisement))
            lastStored[discovery.peripheralID] = .init(timestamp: discovery.timestamp, payloadHash: hash)
        }
    }

    func flushUI() async {
        guard !uiBuffer.isEmpty else { return }
        let updates = Array(uiBuffer.values)
        uiBuffer.removeAll()
        await live.apply(updates)
    }

    func flushDatabase() async {
        let now = Date()
        if !pending.isEmpty {
            let batch = pending
            pending.removeAll()
            let fix = await location?.currentFix()
            do {
                let fresh = try await persistence.record(batch, location: fix)
                badges.merge(fresh) { $1 }
                await live.apply(badges: fresh)
            } catch {
                print("BLEScanner: could not store \(batch.count) sightings: \(error)")
            }
        }
        if let sessionID, now.timeIntervalSince(lastSessionTouch) >= 5 {
            try? await persistence.touchScanSession(sessionID, at: now)
            lastSessionTouch = now
        }
    }
}
