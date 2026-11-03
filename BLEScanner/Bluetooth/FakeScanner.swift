import BLECore
import Foundation
import Synchronization

/// A pretend scanner that replays scripted devices. Used by SwiftUI previews,
/// tests, and automatically in the iOS Simulator (which has no Bluetooth), so
/// every screen can be tried without a phone.
final class FakeScanner: BLEScanning {
    struct FakeDevice: Sendable {
        var id: UUID
        var peripheralName: String?
        var baseRSSI: Int
        /// Builds the advertisement for a given tick (ticks count up while scanning).
        var advertisement: @Sendable (Int) -> AdvertisementSnapshot
        var services: [GATTServiceInfo] = []
        /// Characteristic ID → value for reads (nil = read fails with an authentication error).
        var values: [String: Data?] = [:]
        /// Changes its address (so iOS shows a new peripheral ID) every this many ticks, like a phone.
        var rotateEvery: Int? = nil
        /// Signal drifts up and down by this many dB over about 40 s, as if the device were moving.
        var drift: Int = 0

        /// The peripheral ID iOS would show at this tick.
        func peripheralID(at tick: Int) -> UUID {
            guard let rotateEvery else { return id }
            let epoch = tick / rotateEvery
            guard epoch > 0 else { return id }
            var bytes = id.uuid
            bytes.14 = UInt8(epoch >> 8 & 0xFF)
            bytes.15 = UInt8(epoch & 0xFF)
            return UUID(uuid: bytes)
        }

        func rssi(at tick: Int) -> Int {
            baseRSSI + Int((Double(drift) * sin(Double(tick) / 25)).rounded()) + Int.random(in: -4...4)
        }
    }

    private struct State {
        var devices: [FakeDevice]
        var stateContinuation: AsyncStream<ScannerState>.Continuation?
        var discoveryContinuation: AsyncStream<Discovery>.Continuation?
        var scanTask: Task<Void, Never>?
    }

    private let state: Mutex<State>
    private let interval: Duration

    init(devices: [FakeDevice] = FakeScanner.sampleDevices, interval: Duration = .milliseconds(250)) {
        state = Mutex(State(devices: devices))
        self.interval = interval
    }

    func stateUpdates() -> AsyncStream<ScannerState> {
        let (stream, continuation) = AsyncStream.makeStream(of: ScannerState.self, bufferingPolicy: .bufferingNewest(1))
        continuation.yield(.ready)
        state.withLock { $0.stateContinuation = continuation }
        return stream
    }

    func discoveries() -> AsyncStream<Discovery> {
        let (stream, continuation) = AsyncStream.makeStream(of: Discovery.self, bufferingPolicy: .bufferingNewest(500))
        state.withLock {
            $0.discoveryContinuation?.finish()
            $0.discoveryContinuation = continuation
        }
        return stream
    }

    func startScanning() {
        let interval = interval
        let task = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                let (devices, continuation) = self.state.withLock { ($0.devices, $0.discoveryContinuation) }
                for device in devices {
                    continuation?.yield(Discovery(
                        peripheralID: device.peripheralID(at: tick), peripheralName: device.peripheralName,
                        rssi: device.rssi(at: tick), advertisement: device.advertisement(tick), timestamp: Date()))
                }
                tick += 1
                try? await Task.sleep(for: interval)
            }
        }
        state.withLock {
            $0.scanTask?.cancel()
            $0.scanTask = task
        }
    }

    func stopScanning() {
        state.withLock {
            $0.scanTask?.cancel()
            $0.scanTask = nil
        }
    }

    func connect(to peripheralID: UUID) async throws -> any GATTSession {
        try await Task.sleep(for: .milliseconds(600))
        // Rotated IDs differ from the base ID only in the last two bytes.
        let matches: (FakeDevice) -> Bool = { device in
            withUnsafeBytes(of: device.id.uuid) { Array($0.prefix(14)) } == withUnsafeBytes(of: peripheralID.uuid) { Array($0.prefix(14)) }
        }
        guard let device = state.withLock({ $0.devices.first(where: matches) }) else { throw BLEError.notInRange }
        return FakeGATTSession(device: device)
    }
}

final class FakeGATTSession: GATTSession {
    let peripheralID: UUID
    private let device: FakeScanner.FakeDevice
    private let state = Mutex<(continuation: AsyncStream<GATTSessionEvent>.Continuation?, tasks: [String: Task<Void, Never>])>((nil, [:]))

    init(device: FakeScanner.FakeDevice) {
        self.device = device
        peripheralID = device.id
    }

    func events() -> AsyncStream<GATTSessionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: GATTSessionEvent.self)
        state.withLock { $0.continuation = continuation }
        return stream
    }

    func discoverAll() async throws -> [GATTServiceInfo] {
        try await Task.sleep(for: .milliseconds(400))
        return device.services
    }

    func read(_ characteristicID: String) async throws -> Data {
        try await Task.sleep(for: .milliseconds(150))
        guard let entry = device.values[characteristicID] else { throw BLEError.notReadable }
        guard let value = entry else { throw FakeError.insufficientAuthentication }
        return value
    }

    func subscribe(_ characteristicID: String) async throws {
        let task = Task { [weak self] in
            var beat = 60
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                beat = min(180, max(50, beat + Int.random(in: -3...4)))
                let continuation = self?.state.withLock { $0.continuation }
                // Heart Rate Measurement format: flags byte, then uint8 bpm.
                continuation?.yield(.value(characteristicID: characteristicID, data: Data([0x00, UInt8(beat)]), at: Date()))
            }
        }
        state.withLock {
            $0.tasks[characteristicID]?.cancel()
            $0.tasks[characteristicID] = task
        }
    }

    func unsubscribe(_ characteristicID: String) {
        state.withLock { $0.tasks.removeValue(forKey: characteristicID)?.cancel() }
    }

    func disconnect() {
        state.withLock {
            for task in $0.tasks.values { task.cancel() }
            $0.tasks.removeAll()
            $0.continuation?.yield(.disconnected(reason: nil))
            $0.continuation?.finish()
        }
    }

    enum FakeError: LocalizedError {
        case insufficientAuthentication
        var errorDescription: String? { "Authentication is insufficient." }
    }
}

extension FakeScanner {
    /// A handful of devices like the ones in a typical home.
    static let sampleDevices: [FakeDevice] = [
        // A Govee-style thermometer: temperature and humidity packed into bytes 3-5, battery in byte 6.
        FakeDevice(id: UUID(uuidString: "1A1F0000-0000-4000-8000-000000000001")!, peripheralName: nil, baseRSSI: -58,
                   advertisement: { tick in
                       let reading = 215_450 + (tick / 20) % 40   // slowly drifting value
                       return AdvertisementSnapshot(
                           localName: "GVH5075_9C1A",
                           manufacturerData: Data([0x88, 0xEC, 0x00, UInt8(reading >> 16 & 0xFF), UInt8(reading >> 8 & 0xFF),
                                                   UInt8(reading & 0xFF), 0x5A, 0x00]),
                           serviceUUIDs: ["EC88"], isConnectable: true)
                   }),
        // A Xiaomi-style sensor broadcasting MiBeacon service data, which includes its address (reversed).
        FakeDevice(id: UUID(uuidString: "2A1F0000-0000-4000-8000-000000000002")!, peripheralName: "LYWSD03MMC", baseRSSI: -71,
                   advertisement: { tick in
                       let counter = UInt8((tick / 8) & 0xFF)
                       return AdvertisementSnapshot(
                           localName: "LYWSD03MMC",
                           serviceData: ["FE95": Data([0x50, 0x20, 0x5B, 0x05, counter, 0x56, 0x34, 0x12, 0xC8, 0x9E, 0x00, 0x09])],
                           isConnectable: true)
                   }),
        // A speaker.
        FakeDevice(id: UUID(uuidString: "3A1F0000-0000-4000-8000-000000000003")!, peripheralName: "JBL Flip 5", baseRSSI: -64,
                   advertisement: { _ in
                       AdvertisementSnapshot(localName: "JBL Flip 5",
                                             manufacturerData: Data([0x57, 0x00, 0x1E, 0x03, 0x01, 0x00]),
                                             serviceData: ["FE2C": Data([0x00, 0x9A, 0x4C])],
                                             txPowerLevel: -6, isConnectable: true)
                   },
                   services: [
                       GATTServiceInfo(id: "s0", uuid: "180A", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s0.c0", uuid: "2A29", properties: [.read]),
                           GATTCharacteristicInfo(id: "s0.c1", uuid: "2A24", properties: [.read]),
                           GATTCharacteristicInfo(id: "s0.c2", uuid: "2A25", properties: [.read]),
                       ]),
                       GATTServiceInfo(id: "s1", uuid: "180F", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s1.c0", uuid: "2A19", properties: [.read, .notify],
                                                  descriptors: [GATTDescriptorInfo(id: "s1.c0.d0", uuid: "2902")]),
                       ]),
                       GATTServiceInfo(id: "s2", uuid: "65786365-6C70-6F69-6E74-2E636F6D0000", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s2.c0", uuid: "65786365-6C70-6F69-6E74-2E636F6D0001", properties: [.read, .write]),
                       ]),
                   ],
                   values: [
                       "s0.c0": Data("Harman International".utf8),
                       "s0.c1": Data("JBL Flip 5".utf8),
                       "s0.c2": Data("SN 00:1D:DF:4A:22:10".utf8),
                       "s1.c0": Data([0x5F]),
                       "s2.c0": nil,   // fails like a characteristic that needs pairing
                   ]),
        // A heart-rate strap that streams notifications.
        FakeDevice(id: UUID(uuidString: "4A1F0000-0000-4000-8000-000000000004")!, peripheralName: "HRM-Pro", baseRSSI: -49,
                   advertisement: { _ in
                       AdvertisementSnapshot(localName: "HRM-Pro:123456", manufacturerData: Data([0x87, 0x00, 0x10, 0x04]),
                                             serviceUUIDs: ["180D", "180F"], isConnectable: true)
                   },
                   services: [
                       GATTServiceInfo(id: "s0", uuid: "180D", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s0.c0", uuid: "2A37", properties: [.notify],
                                                  descriptors: [GATTDescriptorInfo(id: "s0.c0.d0", uuid: "2902")]),
                           GATTCharacteristicInfo(id: "s0.c1", uuid: "2A38", properties: [.read]),
                       ]),
                   ],
                   values: ["s0.c1": Data([0x01])], drift: 14),
        // An iPhone: no name, Apple manufacturer data that changes constantly,
        // and a new address (new iOS peripheral ID) every 30 seconds.
        FakeDevice(id: UUID(uuidString: "5A1F0000-0000-4000-8000-000000000005")!, peripheralName: nil, baseRSSI: -77,
                   advertisement: { tick in
                       AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x10, 0x05, 0x1B, 0x18,
                                                                     UInt8((tick * 37) & 0xFF), UInt8((tick * 11) & 0xFF), 0x44]),
                                             isConnectable: false)
                   },
                   rotateEvery: 120),
        // Two more phones further away, so look-alikes can be grouped.
        FakeDevice(id: UUID(uuidString: "7A1F0000-0000-4000-8000-000000000007")!, peripheralName: nil, baseRSSI: -86,
                   advertisement: { tick in
                       AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x10, 0x06, 0x31, 0x1C,
                                                                     UInt8((tick * 13) & 0xFF), 0x02, 0x7A, 0x10]),
                                             isConnectable: true)
                   }),
        FakeDevice(id: UUID(uuidString: "8A1F0000-0000-4000-8000-000000000008")!, peripheralName: nil, baseRSSI: -91,
                   advertisement: { tick in
                       AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x10, 0x05, 0x01, 0x18,
                                                                     UInt8((tick * 5) & 0xFF), 0x3C, 0x00]),
                                             isConnectable: false)
                   }),
        // An Eddystone beacon.
        FakeDevice(id: UUID(uuidString: "6A1F0000-0000-4000-8000-000000000006")!, peripheralName: nil, baseRSSI: -85,
                   advertisement: { _ in
                       AdvertisementSnapshot(serviceData: ["FEAA": Data([0x10, 0xEB, 0x03] + Array("example".utf8))],
                                             serviceUUIDs: ["FEAA"], isConnectable: false)
                   }),
    ]
}
