import BLECore
import CoreBluetooth
import Foundation

/// A connection to one device: discovers its GATT tree, reads values and
/// subscribes to notifications. It has no write method of its own: experiment
/// mode's `ExperimentWriter` (the only code that writes) uses `performWrite`.
///
/// CoreBluetooth reports results through delegate callbacks; this class turns
/// each request into an `async` call by parking a continuation until the
/// matching callback arrives (or a timeout fires).
///
/// `@unchecked Sendable`: every mutable property is only touched on `queue`.
final class CoreBluetoothGATTSession: NSObject, GATTSession, CBPeripheralDelegate, @unchecked Sendable {
    let peripheralID: UUID
    private let peripheral: CBPeripheral
    private let queue: DispatchQueue
    private weak var scanner: CoreBluetoothScanner?

    private var characteristicsByID: [String: CBCharacteristic] = [:]
    private var idsByCharacteristic: [ObjectIdentifier: String] = [:]
    private var discovery: CheckedContinuation<[GATTServiceInfo], Error>?
    private var servicesLeft = 0
    private var characteristicsLeft = 0
    private var reads: [String: CheckedContinuation<Data, Error>] = [:]
    private var subscribes: [String: CheckedContinuation<Void, Error>] = [:]
    private var writes: [String: CheckedContinuation<Bool, Error>] = [:]
    /// User-description descriptors (2901) still being read during discovery.
    private var descriptionsLeft = 0
    private var eventContinuation: AsyncStream<GATTSessionEvent>.Continuation?
    private var isDisconnected = false
    /// Each request gets a token so a timeout only cancels the request that started it.
    private var nextToken = 0
    private var tokens: [String: Int] = [:]

    private func makeToken(_ key: String) -> Int {
        nextToken += 1
        tokens[key] = nextToken
        return nextToken
    }

    /// Runs `body` after `delay` only if the request with this token is still the current one.
    private func onTimeout(_ key: String, _ token: Int, after delay: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + delay) {
            guard self.tokens[key] == token else { return }
            self.tokens[key] = nil
            body()
        }
    }

    static let discoveryTimeout: TimeInterval = 20
    /// Long, because a read can wait on the iOS pairing prompt.
    static let readTimeout: TimeInterval = 30

    init(peripheral: CBPeripheral, queue: DispatchQueue, scanner: CoreBluetoothScanner) {
        self.peripheralID = peripheral.identifier
        self.peripheral = peripheral
        self.queue = queue
        self.scanner = scanner
        super.init()
        peripheral.delegate = self
    }

    func events() -> AsyncStream<GATTSessionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: GATTSessionEvent.self, bufferingPolicy: .bufferingNewest(1000))
        queue.async {
            self.eventContinuation?.finish()
            self.eventContinuation = continuation
            if self.isDisconnected { continuation.yield(.disconnected(reason: nil)); continuation.finish() }
        }
        return stream
    }

    func discoverAll() async throws -> [GATTServiceInfo] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !self.isDisconnected else { return continuation.resume(throwing: BLEError.disconnected) }
                guard self.discovery == nil else { return continuation.resume(throwing: BLEError.busy) }
                self.discovery = continuation
                self.peripheral.discoverServices(nil)   // nil = all services
                self.onTimeout("discovery", self.makeToken("discovery"), after: Self.discoveryTimeout) {
                    self.discovery?.resume(throwing: BLEError.timeout("Discovering services"))
                    self.discovery = nil
                }
            }
        }
    }

    func read(_ characteristicID: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !self.isDisconnected else { return continuation.resume(throwing: BLEError.disconnected) }
                guard let characteristic = self.characteristicsByID[characteristicID],
                      characteristic.properties.contains(.read) else { return continuation.resume(throwing: BLEError.notReadable) }
                guard self.reads[characteristicID] == nil else { return continuation.resume(throwing: BLEError.busy) }
                self.reads[characteristicID] = continuation
                self.peripheral.readValue(for: characteristic)
                self.onTimeout("read " + characteristicID, self.makeToken("read " + characteristicID), after: Self.readTimeout) {
                    self.reads.removeValue(forKey: characteristicID)?.resume(throwing: BLEError.timeout("Reading"))
                }
            }
        }
    }

    func subscribe(_ characteristicID: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard !self.isDisconnected else { return continuation.resume(throwing: BLEError.disconnected) }
                guard let characteristic = self.characteristicsByID[characteristicID] else {
                    return continuation.resume(throwing: BLEError.notReadable)
                }
                guard self.subscribes[characteristicID] == nil else { return continuation.resume(throwing: BLEError.busy) }
                self.subscribes[characteristicID] = continuation
                // The one documented exception to read-only: this sets the
                // device's notification flag (its 2902 descriptor) so it pushes values to us.
                self.peripheral.setNotifyValue(true, for: characteristic)
                self.onTimeout("sub " + characteristicID, self.makeToken("sub " + characteristicID), after: Self.readTimeout) {
                    self.subscribes.removeValue(forKey: characteristicID)?.resume(throwing: BLEError.timeout("Subscribing"))
                }
            }
        }
    }

    func unsubscribe(_ characteristicID: String) {
        queue.async {
            guard !self.isDisconnected, let characteristic = self.characteristicsByID[characteristicID] else { return }
            self.peripheral.setNotifyValue(false, for: characteristic)
        }
    }

    func disconnect() {
        scanner?.cancelConnection(peripheralID)
    }

    /// Called by the scanner (on `queue`) when the link drops.
    func handleDisconnect(reason: String?) {
        isDisconnected = true
        discovery?.resume(throwing: BLEError.disconnected)
        discovery = nil
        for (_, read) in reads { read.resume(throwing: BLEError.disconnected) }
        reads.removeAll()
        for (_, subscribe) in subscribes { subscribe.resume(throwing: BLEError.disconnected) }
        subscribes.removeAll()
        for (_, write) in writes { write.resume(throwing: BLEError.disconnected) }
        writes.removeAll()
        eventContinuation?.yield(.disconnected(reason: reason))
        eventContinuation?.finish()
    }

    // MARK: Discovery callbacks

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            discovery?.resume(throwing: error)
            discovery = nil
            return
        }
        let services = peripheral.services ?? []
        servicesLeft = services.count
        characteristicsLeft = 0
        if services.isEmpty { finishDiscovery() }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // An error for one service is not fatal; it just shows up with no characteristics.
        let characteristics = service.characteristics ?? []
        characteristicsLeft += characteristics.count
        servicesLeft -= 1
        for characteristic in characteristics { peripheral.discoverDescriptors(for: characteristic) }
        finishDiscoveryIfDone()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) {
        characteristicsLeft -= 1
        // The device's own name for the characteristic ("user description", 2901),
        // which helps spot risky ones like "Factory reset". Read it if offered.
        for descriptor in characteristic.descriptors ?? [] where descriptor.uuid == CBUUID(string: CBUUIDCharacteristicUserDescriptionString) {
            descriptionsLeft += 1
            peripheral.readValue(for: descriptor)
        }
        if descriptionsLeft > 0 {
            // Don't let a slow or protected description hold up discovery.
            queue.asyncAfter(deadline: .now() + 5) {
                self.descriptionsLeft = 0
                self.finishDiscoveryIfDone()
            }
        }
        finishDiscoveryIfDone()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: Error?) {
        descriptionsLeft = max(0, descriptionsLeft - 1)
        finishDiscoveryIfDone()
    }

    private func finishDiscoveryIfDone() {
        if servicesLeft <= 0, characteristicsLeft <= 0, descriptionsLeft <= 0 { finishDiscovery() }
    }

    private static func userDescription(of characteristic: CBCharacteristic) -> String? {
        let descriptor = characteristic.descriptors?.first { $0.uuid == CBUUID(string: CBUUIDCharacteristicUserDescriptionString) }
        switch descriptor?.value {
        case let text as String: return text.isEmpty ? nil : text
        case let data as Data: return String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
        default: return nil
        }
    }

    private func finishDiscovery() {
        guard let discovery else { return }
        self.discovery = nil
        tokens["discovery"] = nil
        characteristicsByID.removeAll()
        idsByCharacteristic.removeAll()
        var tree: [GATTServiceInfo] = []
        for (s, service) in (peripheral.services ?? []).enumerated() {
            var characteristics: [GATTCharacteristicInfo] = []
            for (c, characteristic) in (service.characteristics ?? []).enumerated() {
                let id = "s\(s).c\(c)"
                characteristicsByID[id] = characteristic
                idsByCharacteristic[ObjectIdentifier(characteristic)] = id
                let descriptors = (characteristic.descriptors ?? []).enumerated().map { d, descriptor in
                    GATTDescriptorInfo(id: "\(id).d\(d)", uuid: descriptor.uuid.uuidString)
                }
                var info = GATTCharacteristicInfo(id: id, uuid: characteristic.uuid.uuidString,
                                                  properties: Self.properties(characteristic.properties), descriptors: descriptors)
                info.userDescription = Self.userDescription(of: characteristic)
                characteristics.append(info)
            }
            tree.append(GATTServiceInfo(id: "s\(s)", uuid: service.uuid.uuidString, isPrimary: service.isPrimary,
                                        characteristics: characteristics))
        }
        discovery.resume(returning: tree)
    }

    static func properties(_ properties: CBCharacteristicProperties) -> [GATTProperty] {
        let mapping: [(CBCharacteristicProperties, GATTProperty)] = [
            (.broadcast, .broadcast), (.read, .read), (.writeWithoutResponse, .writeWithoutResponse),
            (.write, .write), (.notify, .notify), (.indicate, .indicate),
            (.authenticatedSignedWrites, .authenticatedSignedWrites), (.extendedProperties, .extendedProperties),
        ]
        return mapping.filter { properties.contains($0.0) }.map(\.1)
    }

    // MARK: Value callbacks

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let id = idsByCharacteristic[ObjectIdentifier(characteristic)] else { return }
        if let read = reads.removeValue(forKey: id) {
            tokens["read " + id] = nil
            if let error { read.resume(throwing: error) } else { read.resume(returning: characteristic.value ?? Data()) }
        } else if error == nil, let value = characteristic.value {
            // No read was waiting, so this is a notification.
            eventContinuation?.yield(.value(characteristicID: id, data: value, at: Date()))
        }
    }

    // MARK: Experiment mode (used only by ExperimentWriter, after its gate)

    /// What the live connection says about a characteristic (its properties and description).
    func characteristicInfo(_ id: String) async -> GATTCharacteristicInfo? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let characteristic = self.characteristicsByID[id] else { return continuation.resume(returning: nil) }
                var info = GATTCharacteristicInfo(id: id, uuid: characteristic.uuid.uuidString,
                                                  properties: Self.properties(characteristic.properties))
                info.userDescription = Self.userDescription(of: characteristic)
                continuation.resume(returning: info)
            }
        }
    }

    /// The most bytes one write of this type can carry on this connection.
    func maximumWriteLength(_ type: WriteType) async -> Int {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.peripheral.maximumWriteValueLength(for: type == .withResponse ? .withResponse : .withoutResponse))
            }
        }
    }

    /// Runs one write. `send` does the actual sending (it lives in ExperimentWriter);
    /// this waits for the device's confirmation when there is one. No retries.
    /// Returns true when the device confirmed (write with response).
    func performWrite(_ id: String, type: WriteType,
                      send: @escaping @Sendable (CBPeripheral, CBCharacteristic, CBCharacteristicWriteType) -> Void) async throws -> Bool {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            queue.async {
                guard !self.isDisconnected else { return continuation.resume(throwing: BLEError.disconnected) }
                guard let characteristic = self.characteristicsByID[id] else { return continuation.resume(throwing: BLEError.notReadable) }
                switch type {
                case .withoutResponse:
                    // iOS queues these; when its queue is full it says so here, and the owner can try again.
                    guard self.peripheral.canSendWriteWithoutResponse else { return continuation.resume(throwing: BLEError.busy) }
                    send(self.peripheral, characteristic, .withoutResponse)
                    continuation.resume(returning: false)
                case .withResponse:
                    guard self.writes[id] == nil else { return continuation.resume(throwing: BLEError.busy) }
                    self.writes[id] = continuation
                    send(self.peripheral, characteristic, .withResponse)
                    // Long, because the first write to a protected characteristic can wait on the pairing prompt.
                    self.onTimeout("write " + id, self.makeToken("write " + id), after: Self.readTimeout) {
                        self.writes.removeValue(forKey: id)?.resume(throwing: BLEError.timeout("Writing"))
                    }
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let id = idsByCharacteristic[ObjectIdentifier(characteristic)], let write = writes.removeValue(forKey: id) else { return }
        tokens["write " + id] = nil
        if let error { write.resume(throwing: error) } else { write.resume(returning: true) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let id = idsByCharacteristic[ObjectIdentifier(characteristic)],
              let subscribe = subscribes.removeValue(forKey: id) else { return }
        tokens["sub " + id] = nil
        if let error { subscribe.resume(throwing: error) } else { subscribe.resume() }
    }
}
