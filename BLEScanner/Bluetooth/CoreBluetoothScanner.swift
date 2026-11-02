import BLECore
import CoreBluetooth
import Foundation

/// The real scanner. One `CBCentralManager` ("central" = the side that scans
/// and connects; the gadgets are "peripherals") whose callbacks all run on
/// one private serial queue.
///
/// `@unchecked Sendable`: every mutable property is only touched on `queue`.
final class CoreBluetoothScanner: NSObject, BLEScanning, @unchecked Sendable {
    private let queue = DispatchQueue(label: "BLEScanner.bluetooth", qos: .userInitiated)
    private var central: CBCentralManager?
    private var wantsScanning = false
    private var state: ScannerState = .unknown
    /// CoreBluetooth only lets us connect to peripherals we still hold a reference to.
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var stateContinuation: AsyncStream<ScannerState>.Continuation?
    private var discoveryContinuation: AsyncStream<Discovery>.Continuation?
    private var pendingConnections: [UUID: CheckedContinuation<any GATTSession, Error>] = [:]
    private var sessions: [UUID: CoreBluetoothGATTSession] = [:]
    private var lastHeard: [UUID: Date] = [:]
    private var lastCleanup = Date()
    private var connectAttempt = 0
    private var connectAttempts: [UUID: Int] = [:]

    static let connectTimeout: TimeInterval = 15

    func stateUpdates() -> AsyncStream<ScannerState> {
        let (stream, continuation) = AsyncStream.makeStream(of: ScannerState.self, bufferingPolicy: .bufferingNewest(1))
        queue.async {
            self.stateContinuation?.finish()
            self.stateContinuation = continuation
            continuation.yield(self.state)
        }
        return stream
    }

    func discoveries() -> AsyncStream<Discovery> {
        // Bounded buffer, newest packets win: a burst cannot grow memory without limit.
        let (stream, continuation) = AsyncStream.makeStream(of: Discovery.self, bufferingPolicy: .bufferingNewest(500))
        queue.async {
            self.discoveryContinuation?.finish()
            self.discoveryContinuation = continuation
        }
        return stream
    }

    func startScanning() {
        queue.async {
            self.wantsScanning = true
            if self.central == nil {
                // Creating the manager is what makes iOS ask for Bluetooth permission.
                self.central = CBCentralManager(delegate: self, queue: self.queue,
                                                options: [CBCentralManagerOptionShowPowerAlertKey: true])
            } else {
                self.applyScanning()
            }
        }
    }

    func stopScanning() {
        queue.async {
            self.wantsScanning = false
            self.applyScanning()
        }
    }

    private func applyScanning() {
        guard let central, central.state == .poweredOn else { return }
        if wantsScanning {
            // Duplicates allowed: report every packet (in the foreground), not
            // just the first one per device, so signal strength updates live.
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else {
            central.stopScan()
        }
    }

    func connect(to peripheralID: UUID) async throws -> any GATTSession {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let central = self.central, central.state == .poweredOn else {
                    return continuation.resume(throwing: BLEError.notReady)
                }
                guard let peripheral = self.peripherals[peripheralID] else {
                    return continuation.resume(throwing: BLEError.notInRange)
                }
                if let session = self.sessions[peripheralID] { return continuation.resume(returning: session) }
                guard self.pendingConnections[peripheralID] == nil else { return continuation.resume(throwing: BLEError.busy) }
                self.pendingConnections[peripheralID] = continuation
                self.connectAttempt += 1
                let attempt = self.connectAttempt
                self.connectAttempts[peripheralID] = attempt
                central.connect(peripheral)
                self.queue.asyncAfter(deadline: .now() + Self.connectTimeout) {
                    // Only time out the attempt that started this timer.
                    guard self.connectAttempts[peripheralID] == attempt,
                          let pending = self.pendingConnections.removeValue(forKey: peripheralID) else { return }
                    if let peripheral = self.peripherals[peripheralID] { self.central?.cancelPeripheralConnection(peripheral) }
                    pending.resume(throwing: BLEError.timeout("Connecting"))
                }
            }
        }
    }

    /// Devices that rotate their address show up as a new peripheral every few
    /// minutes, so drop references to ones not heard for 10 minutes (unless connected).
    private func forgetQuietPeripheralsNow() {
        let now = Date()
        guard now.timeIntervalSince(lastCleanup) > 60 else { return }
        lastCleanup = now
        for (id, heard) in lastHeard where now.timeIntervalSince(heard) > 600
            && sessions[id] == nil && pendingConnections[id] == nil {
            peripherals[id] = nil
            lastHeard[id] = nil
        }
    }

    /// Called by a session when the owner taps Disconnect.
    func cancelConnection(_ peripheralID: UUID) {
        queue.async {
            if let peripheral = self.peripherals[peripheralID] { self.central?.cancelPeripheralConnection(peripheral) }
        }
    }
}

extension CoreBluetoothScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let newState: ScannerState
        switch central.state {
        case .poweredOn: newState = .ready
        case .poweredOff: newState = .poweredOff
        case .unauthorized: newState = .unauthorized
        case .unsupported: newState = .unsupported
        case .resetting: newState = .resetting
        default: newState = .unknown
        }
        state = newState
        stateContinuation?.yield(newState)
        if newState == .ready {
            applyScanning()
        } else {
            // Connections do not survive Bluetooth turning off.
            for (_, pending) in pendingConnections { pending.resume(throwing: BLEError.notReady) }
            pendingConnections.removeAll()
            for (_, session) in sessions { session.handleDisconnect(reason: "Bluetooth turned off") }
            sessions.removeAll()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral
        lastHeard[peripheral.identifier] = Date()
        forgetQuietPeripheralsNow()
        let rssi = RSSI.intValue
        guard rssi != 127 else { return }   // 127 means "not available"
        // Convert the untyped dictionary into a Sendable value right here, on our own queue.
        let snapshot = AdvertisementSnapshot(dictionary: advertisementData) { ($0 as? CBUUID)?.uuidString }
        discoveryContinuation?.yield(Discovery(peripheralID: peripheral.identifier, peripheralName: peripheral.name,
                                               rssi: rssi, advertisement: snapshot, timestamp: Date()))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let session = CoreBluetoothGATTSession(peripheral: peripheral, queue: queue, scanner: self)
        sessions[peripheral.identifier] = session
        pendingConnections.removeValue(forKey: peripheral.identifier)?.resume(returning: session)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        pendingConnections.removeValue(forKey: peripheral.identifier)?
            .resume(throwing: error ?? BLEError.disconnected)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        pendingConnections.removeValue(forKey: peripheral.identifier)?.resume(throwing: error ?? BLEError.disconnected)
        sessions.removeValue(forKey: peripheral.identifier)?.handleDisconnect(reason: error?.localizedDescription)
    }
}
