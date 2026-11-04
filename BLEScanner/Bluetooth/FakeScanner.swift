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
        /// The device's own descriptions of characteristics (descriptor 2901).
        var descriptions: [String: String] = [:]
        /// Subscribing streams a made-up heart-rate value every second (false: only reactions are sent).
        var streamsHeartRate = true
        /// What a write does to the pretend device: updates `values`, returns the IDs that changed.
        var reaction: @Sendable (_ characteristicID: String, _ written: Data, _ values: inout [String: Data?]) -> [String] = { _, _, _ in [] }
        /// Values that change by themselves over time (like a door being opened), given what's stored.
        var live: @Sendable (_ characteristicID: String, _ stored: Data?, _ now: Date) -> Data? = { _, stored, _ in stored }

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
        return FakeGATTSession(device: device, peripheralID: peripheralID)
    }
}

final class FakeGATTSession: GATTSession {
    struct State {
        var continuation: AsyncStream<GATTSessionEvent>.Continuation?
        var tasks: [String: Task<Void, Never>] = [:]
        var values: [String: Data?]
        var subscribed: Set<String> = []
        /// Every write that reached this pretend device, oldest first (for tests).
        var received: [WriteRequest] = []
        /// Scripted failure for the next write, as (domain, code).
        var failNextWrite: (String, Int)?
    }

    let peripheralID: UUID
    let device: FakeScanner.FakeDevice
    let state: Mutex<State>

    init(device: FakeScanner.FakeDevice, peripheralID: UUID? = nil) {
        self.device = device
        self.peripheralID = peripheralID ?? device.id
        state = Mutex(State(values: device.values))
    }

    func events() -> AsyncStream<GATTSessionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: GATTSessionEvent.self)
        state.withLock { $0.continuation = continuation }
        return stream
    }

    func discoverAll() async throws -> [GATTServiceInfo] {
        try await Task.sleep(for: .milliseconds(400))
        return device.services.map { service in
            var service = service
            for index in service.characteristics.indices {
                service.characteristics[index].userDescription = device.descriptions[service.characteristics[index].id]
            }
            return service
        }
    }

    func read(_ characteristicID: String) async throws -> Data {
        try await Task.sleep(for: .milliseconds(150))
        let stored = state.withLock { $0.values[characteristicID] }
        guard let entry = stored else { throw BLEError.notReadable }
        guard let value = device.live(characteristicID, entry, Date()) else { throw FakeError.insufficientAuthentication }
        return value
    }

    func subscribe(_ characteristicID: String) async throws {
        state.withLock { _ = $0.subscribed.insert(characteristicID) }
        guard device.streamsHeartRate else { return }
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
        state.withLock {
            $0.subscribed.remove(characteristicID)
            $0.tasks.removeValue(forKey: characteristicID)?.cancel()
        }
    }

    func disconnect() {
        state.withLock {
            for task in $0.tasks.values { task.cancel() }
            $0.tasks.removeAll()
            $0.continuation?.yield(.disconnected(reason: nil))
            $0.continuation?.finish()
        }
    }

    // MARK: Experiment mode (called only by ExperimentWriter, after its gate)

    func characteristicInfo(_ id: String) -> GATTCharacteristicInfo? {
        device.services.lazy.flatMap(\.characteristics).first { $0.id == id }.map {
            var info = $0
            info.userDescription = device.descriptions[id]
            return info
        }
    }

    /// Pretends the device received a write. Returns true when it "confirmed".
    func receive(_ request: WriteRequest) async throws -> Bool {
        try await Task.sleep(for: .milliseconds(200))
        let (failure, changed, continuation): ((String, Int)?, [String], AsyncStream<GATTSessionEvent>.Continuation?) = state.withLock {
            $0.received.append(request)
            if let failure = $0.failNextWrite {
                $0.failNextWrite = nil
                return (failure, [], nil)
            }
            let changed = device.reaction(request.characteristicID, request.bytes, &$0.values)
            return (nil, changed.filter($0.subscribed.contains), $0.continuation)
        }
        if let (domain, code) = failure {
            throw NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "Scripted failure"])
        }
        for id in changed {
            if let value = try? await read(id) { continuation?.yield(.value(characteristicID: id, data: value, at: Date())) }
        }
        return request.writeType == .withResponse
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
        // A washing machine with a made-up protocol, so experiment mode can be tried without one:
        // a status value (door, program, running) that notifies, a command it reacts to,
        // a "Factory reset" setting (labelled suspicious) and a firmware-update channel (blocked).
        FakeDevice(id: UUID(uuidString: "9A1F0000-0000-4000-8000-000000000009")!, peripheralName: "WSH-2041", baseRSSI: -55,
                   advertisement: { _ in
                       AdvertisementSnapshot(localName: "WSH-2041", manufacturerData: Data([0xFF, 0xFF, 0x02, 0x01]),
                                             serviceUUIDs: ["7E570000-0000-4000-8000-00000000AAAA"], isConnectable: true)
                   },
                   services: [
                       GATTServiceInfo(id: "s0", uuid: "180A", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s0.c0", uuid: "2A29", properties: [.read]),
                           GATTCharacteristicInfo(id: "s0.c1", uuid: "2A24", properties: [.read]),
                       ]),
                       GATTServiceInfo(id: "s1", uuid: "7E570000-0000-4000-8000-00000000AAAA", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s1.c0", uuid: "7E570001-0000-4000-8000-00000000AAAA", properties: [.read, .notify],
                                                  descriptors: [GATTDescriptorInfo(id: "s1.c0.d0", uuid: "2902"), GATTDescriptorInfo(id: "s1.c0.d1", uuid: "2901")]),
                           GATTCharacteristicInfo(id: "s1.c1", uuid: "7E570002-0000-4000-8000-00000000AAAA", properties: [.write, .writeWithoutResponse],
                                                  descriptors: [GATTDescriptorInfo(id: "s1.c1.d0", uuid: "2901")]),
                           GATTCharacteristicInfo(id: "s1.c2", uuid: "7E570003-0000-4000-8000-00000000AAAA", properties: [.read, .write],
                                                  descriptors: [GATTDescriptorInfo(id: "s1.c2.d0", uuid: "2901")]),
                       ]),
                       GATTServiceInfo(id: "s2", uuid: "FE59", isPrimary: true, characteristics: [
                           GATTCharacteristicInfo(id: "s2.c0", uuid: "8EC90003-F315-4F60-9FB8-838830DAEA50", properties: [.write, .indicate]),
                       ]),
                   ],
                   values: [
                       "s0.c0": Data("Unknown Appliance Co".utf8),
                       "s0.c1": Data("WSH-2041".utf8),
                       "s1.c0": Data([0x00, 0x03, 0x00, 0x00]),   // door, program, running, last command
                       "s1.c2": Data([0x00]),
                   ],
                   descriptions: ["s1.c0": "Status", "s1.c1": "Command", "s1.c2": "Factory reset"],
                   streamsHeartRate: false,
                   reaction: { id, written, values in
                       switch id {
                       case "s1.c1":
                           // Pretend 0x01 means "start" and 0x00 "stop"; anything is echoed as the last command.
                           var status = [UInt8]((values["s1.c0"] ?? nil) ?? Data([0, 0, 0, 0]))
                           status[3] = written.first ?? 0
                           if written.first == 0x01 { status[2] = 1 } else if written.first == 0x00 { status[2] = 0 }
                           values["s1.c0"] = Data(status)
                           return ["s1.c0"]
                       case "s1.c2":
                           values["s1.c2"] = written
                           return []
                       default:
                           return []
                       }
                   },
                   live: { id, stored, now in
                       // The door byte flips every 15 seconds, as if someone were opening and closing it.
                       guard id == "s1.c0", var bytes = stored.map([UInt8].init), !bytes.isEmpty else { return stored }
                       bytes[0] = UInt8(Int(now.timeIntervalSince1970 / 15) % 2)
                       return Data(bytes)
                   }),
        // An Eddystone beacon.
        FakeDevice(id: UUID(uuidString: "6A1F0000-0000-4000-8000-000000000006")!, peripheralName: nil, baseRSSI: -85,
                   advertisement: { _ in
                       AdvertisementSnapshot(serviceData: ["FEAA": Data([0x10, 0xEB, 0x03] + Array("example".utf8))],
                                             serviceUUIDs: ["FEAA"], isConnectable: false)
                   }),
    ]
}
