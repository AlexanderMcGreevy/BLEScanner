import BLECore
import Foundation
import Observation

/// One connection to one device, as the GATT explorer sees it. It discovers,
/// reads and subscribes, and saves what it read on the profile. Writes (in
/// experiment mode) go through `AppModel.writer`, never from here directly.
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
    /// Characteristic position ID → stable reference (service, characteristic, instance).
    private(set) var refs: [String: CharacteristicRef] = [:]
    /// Notifications received this connection, oldest first (reads are not included).
    private(set) var notifications: [ObservedNotification] = []
    private(set) var isPinned = false
    private(set) var isSnapshotting = false
    private(set) var isWriting = false
    private var session: (any GATTSession)?

    /// The live connection, for the experiment writer.
    var activeSession: (any GATTSession)? { session }
    var isConnected: Bool { phase == .connected && session != nil }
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
            refs = CharacteristicRef.refs(in: services)
            phase = .connected
            await refreshPin(app: app)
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
    func service(of id: String) -> GATTServiceInfo? { find(id)?.0 }

    /// The position ID of a characteristic on this connection, from its stable reference.
    func characteristicID(for target: CharacteristicRef) -> String? {
        refs.first { $0.value == target }?.key
    }

    func refreshPin(app: AppModel) async {
        isPinned = (try? await app.persistence.isPinned(profileID)) ?? false
    }

    /// Turns on notifications for every characteristic that offers them, so a
    /// device's reaction to a button press or a write shows up.
    func subscribeAll(app: AppModel) async {
        for service in services {
            for characteristic in service.characteristics where characteristic.canSubscribe && !subscribed.contains(characteristic.id) {
                await toggleSubscription(characteristic.id, app: app)
            }
        }
    }

    // MARK: Snapshots (read-only: no experiment mode or pin needed)

    /// Reads every readable characteristic and saves the values together.
    @discardableResult
    func takeSnapshot(_ label: ValueSnapshot.Label, app: AppModel, experimentID: UUID? = nil,
                      notificationsSince: Date? = nil) async -> ValueSnapshot? {
        guard isConnected else { return nil }
        isSnapshotting = true
        defer { isSnapshotting = false }
        let takenAt = Date()
        for service in services {
            for characteristic in service.characteristics where characteristic.canRead {
                await read(characteristic.id, app: app, saveAfter: false)
            }
        }
        var values: [ValueSnapshot.Value] = []
        for service in services {
            for characteristic in service.characteristics where characteristic.canRead {
                guard let target = refs[characteristic.id] else { continue }
                values.append(.init(target: target, data: characteristic.lastError == nil ? characteristic.lastValue : nil,
                                    error: characteristic.lastError))
            }
        }
        let snapshot = ValueSnapshot(
            takenAt: takenAt, label: label, peripheralID: peripheralID, values: values,
            subscribed: subscribed.compactMap { refs[$0] }.sorted(),
            notifications: notificationsSince.map { since in notifications.filter { $0.timestamp >= since } } ?? [],
            experimentID: experimentID)
        await app.perform { [profileID] in try await $0.saveSnapshot(snapshot, profileID: profileID) }
        await save(app: app)
        return snapshot
    }

    // MARK: Experiments

    /// How long to watch for the device's reaction after a write.
    static let reactionWindow: Duration = .seconds(2)

    /// One experiment: read back, write (through the gated writer), wait, read
    /// back again, and save it all as a journal entry. A refused write sends
    /// nothing and saves nothing.
    func runExperiment(_ request: WriteRequest, token: ConfirmationToken, app: AppModel, autoSnapshot: Bool,
                       stepperSessionID: UUID? = nil) async -> (WriteResult, ExperimentRecord?) {
        guard let session, isConnected else { return (.refused(.unknownCharacteristic), nil) }
        isWriting = true
        defer { isWriting = false }
        let id = request.characteristicID
        let readable = characteristic(id)?.canRead ?? false
        let recordID = UUID()

        var beforeSnapshot: ValueSnapshot?
        var before: Data?
        if autoSnapshot {
            beforeSnapshot = await takeSnapshot(.beforeWrite, app: app, experimentID: recordID)
            before = beforeSnapshot?.values.first { $0.target == request.target }?.data
        } else if readable {
            before = try? await session.read(id)
        }

        let sentAt = Date()
        let result = await app.writer.write(request, token: token, on: session)
        let outcome: ExperimentRecord.Outcome
        let assessment: WriteRiskAssessment
        let acknowledged: Bool
        switch result {
        case .refused:
            return (result, nil)
        case .sent(let confirmed, let risk, let ack):
            outcome = .init(succeeded: true, confirmed: confirmed)
            (assessment, acknowledged) = (risk, ack)
        case .failed(let failure, let risk, let ack):
            outcome = .init(succeeded: false, confirmed: false, errorDomain: failure.domain, errorCode: failure.code,
                            errorMessage: failure.message)
            (assessment, acknowledged) = (risk, ack)
        }

        try? await Task.sleep(for: Self.reactionWindow)
        var after: Data?
        var afterSnapshot: ValueSnapshot?
        if autoSnapshot, isConnected {
            afterSnapshot = await takeSnapshot(.afterWrite, app: app, experimentID: recordID, notificationsSince: sentAt)
            after = afterSnapshot?.values.first { $0.target == request.target }?.data
        } else if readable, isConnected {
            after = try? await session.read(id)
            if let after { record(after, for: id, at: Date()) }
        }

        let record = ExperimentRecord(
            id: recordID, peripheralID: request.peripheralID, timestamp: sentAt, target: request.target, bytes: request.bytes,
            writeType: request.writeType, outcome: outcome, risk: assessment, acknowledgedUnknownRisk: acknowledged,
            before: before, after: after, notificationsAfter: notifications.filter { $0.timestamp >= sentAt },
            beforeSnapshotID: beforeSnapshot?.id, afterSnapshotID: afterSnapshot?.id, stepperSessionID: stepperSessionID)
        await app.perform { [profileID] in try await $0.saveExperiment(record, profileID: profileID) }
        return (result, record)
    }

    private func handle(_ event: GATTSessionEvent) {
        switch event {
        case .value(let id, let data, let date):
            record(data, for: id, at: date)
            if let target = refs[id] {
                notifications.append(ObservedNotification(target: target, timestamp: date, value: data))
                if notifications.count > Self.logLimit { notifications.removeFirst(notifications.count - Self.logLimit) }
            }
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
