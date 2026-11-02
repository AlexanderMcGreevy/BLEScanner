import BLECore
import Foundation
import Observation

/// One connection to one device, as the GATT explorer sees it. Read-only:
/// it discovers, reads and subscribes, and saves what it read on the profile.
@MainActor @Observable
final class GATTModel {
    enum Phase: Equatable {
        case idle, connecting, discovering, connected
        case disconnected(String?)
        case failed(String)

        var label: String {
            switch self {
            case .idle: "Not connected"
            case .connecting: "Connecting…"
            case .discovering: "Discovering services…"
            case .connected: "Connected"
            case .disconnected(let reason): reason.map { "Disconnected: \($0)" } ?? "Disconnected"
            case .failed(let message): "Couldn't connect: \(message)"
            }
        }
    }

    let profileID: UUID
    let peripheralID: UUID
    private(set) var phase = Phase.idle
    private(set) var services: [GATTServiceInfo] = []
    /// This session's values per characteristic, newest last. Only kept if the owner saves them.
    private(set) var logs: [String: [LogEntry]] = [:]
    private(set) var subscribed: Set<String> = []
    private(set) var busy: Set<String> = []
    private var session: (any GATTSession)?
    private var eventsTask: Task<Void, Never>?
    private var needsSave = false

    static let logLimit = 2000

    init(profileID: UUID, peripheralID: UUID) {
        self.profileID = profileID
        self.peripheralID = peripheralID
    }

    func connect(app: AppModel) async {
        guard session == nil else { return }
        phase = .connecting
        do {
            let session = try await app.scanner.connect(to: peripheralID)
            self.session = session
            eventsTask = Task { [weak self] in
                for await event in session.events() { self?.handle(event) }
            }
            phase = .discovering
            services = try await session.discoverAll()
            phase = .connected
            await save(app: app)
            await readAll(app: app)
        } catch {
            phase = .failed(error.localizedDescription)
            session?.disconnect()
            session = nil
        }
    }

    func disconnect(app: AppModel) async {
        session?.disconnect()
        session = nil
        eventsTask?.cancel()
        subscribed.removeAll()
        if case .connected = phase { phase = .disconnected(nil) }
        await save(app: app)
    }

    func readAll(app: AppModel) async {
        for service in services {
            for characteristic in service.characteristics where characteristic.canRead {
                await read(characteristic.id, app: app, saveAfter: false)
            }
        }
        await save(app: app)
    }

    func read(_ id: String, app: AppModel, saveAfter: Bool = true) async {
        guard let session else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            let value = try await session.read(id)
            record(value, for: id, at: Date())
        } catch {
            // Shown plainly next to the characteristic (e.g. "Authentication is insufficient").
            update(id) { $0.lastError = error.localizedDescription }
            needsSave = true
        }
        if saveAfter { await save(app: app) }
    }

    func toggleSubscription(_ id: String, app: AppModel) async {
        guard let session else { return }
        if subscribed.contains(id) {
            session.unsubscribe(id)
            subscribed.remove(id)
            return
        }
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            try await session.subscribe(id)
            subscribed.insert(id)
        } catch {
            update(id) { $0.lastError = error.localizedDescription }
        }
    }

    func saveLog(_ id: String, app: AppModel) async -> String? {
        guard let entries = logs[id], !entries.isEmpty, let (service, characteristic) = find(id) else { return nil }
        let log = BackupSavedLog(id: UUID(), serviceUUID: service.uuid, characteristicUUID: characteristic.uuid,
                                 savedAt: Date(), entries: entries)
        return await app.perform { [profileID] in try await $0.saveLog(log, for: profileID) }
    }

    /// Saves the tree and last values on the profile (they're part of the profile and its export).
    func save(app: AppModel) async {
        guard !services.isEmpty else { return }
        needsSave = false
        let snapshot = GATTSnapshot(capturedAt: Date(), services: services)
        await app.perform { [profileID] in try await $0.saveGATTSnapshot(snapshot, for: profileID) }
    }

    func saveIfNeeded(app: AppModel) async {
        if needsSave { await save(app: app) }
    }

    func characteristic(_ id: String) -> GATTCharacteristicInfo? { find(id)?.1 }

    private func handle(_ event: GATTSessionEvent) {
        switch event {
        case .value(let id, let data, let date):
            record(data, for: id, at: date)
        case .disconnected(let reason):
            phase = .disconnected(reason)
            session = nil
            subscribed.removeAll()
        }
    }

    private func record(_ value: Data, for id: String, at date: Date) {
        update(id) {
            $0.lastValue = value
            $0.lastValueAt = date
            $0.lastError = nil
        }
        logs[id, default: []].append(LogEntry(timestamp: date, value: value))
        if logs[id]!.count > Self.logLimit { logs[id]!.removeFirst(logs[id]!.count - Self.logLimit) }
        needsSave = true
    }

    private func update(_ id: String, _ change: (inout GATTCharacteristicInfo) -> Void) {
        for s in services.indices {
            if let c = services[s].characteristics.firstIndex(where: { $0.id == id }) {
                change(&services[s].characteristics[c])
                return
            }
        }
    }

    private func find(_ id: String) -> (GATTServiceInfo, GATTCharacteristicInfo)? {
        for service in services {
            if let characteristic = service.characteristics.first(where: { $0.id == id }) { return (service, characteristic) }
        }
        return nil
    }
}
