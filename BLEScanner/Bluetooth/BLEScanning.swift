import BLECore
import Foundation

// The Bluetooth layer. Everything above it uses these small Sendable values
// and the peripheral's UUID; CoreBluetooth objects never leave this folder.

/// What the phone's Bluetooth is doing, in words the owner can act on.
enum ScannerState: Sendable, Equatable {
    case unknown, resetting, unsupported, unauthorized, poweredOff, ready

    /// A message to show, or nil when everything is fine.
    var message: String? {
        switch self {
        case .unknown: "Starting Bluetooth…"
        case .resetting: "Bluetooth is restarting. Scanning resumes when it's back."
        case .unsupported: "This device can't use Bluetooth LE. (The iOS Simulator has no Bluetooth; run on an iPhone.)"
        case .unauthorized: "BLE Scanner isn't allowed to use Bluetooth. Turn it on in Settings → Privacy & Security → Bluetooth."
        case .poweredOff: "Bluetooth is off. Turn it on in Control Center or Settings to scan."
        case .ready: nil
        }
    }
}

/// One advertisement packet as received.
struct Discovery: Sendable {
    var peripheralID: UUID
    /// The name iOS has cached for the device (from an earlier connection or scan
    /// response). Can differ from the advertised `localName`.
    var peripheralName: String?
    /// RSSI ("received signal strength indicator") in dBm. Closer to 0 is
    /// stronger: about -40 is right next to the phone, -90 is barely in range.
    var rssi: Int
    var advertisement: AdvertisementSnapshot
    var timestamp: Date
}

enum BLEError: LocalizedError {
    case notReady
    case notInRange
    case busy
    case timeout(String)
    case disconnected
    case notReadable

    var errorDescription: String? {
        switch self {
        case .notReady: "Bluetooth isn't ready."
        case .notInRange: "The device isn't in range right now."
        case .busy: "Already doing that, please wait."
        case .timeout(let what): "\(what) timed out."
        case .disconnected: "The device disconnected."
        case .notReadable: "This characteristic can't be read."
        }
    }
}

/// Scanning and connecting.
///
/// Rule (read-only): there is deliberately no way to write to a device here.
/// The only thing that touches the device is subscribing, which flips the
/// device's "send me notifications" flag on and off.
protocol BLEScanning: AnyObject, Sendable {
    /// The current state, then every change. One consumer at a time.
    func stateUpdates() -> AsyncStream<ScannerState>
    /// Every advertisement packet while scanning. One consumer at a time.
    func discoveries() -> AsyncStream<Discovery>
    func startScanning()
    func stopScanning()
    /// Connects to a device seen while scanning. iOS may show a pairing prompt.
    func connect(to peripheralID: UUID) async throws -> any GATTSession
}

enum GATTSessionEvent: Sendable {
    /// A notification or indication arrived.
    case value(characteristicID: String, data: Data, at: Date)
    /// The connection ended. `reason` is nil when we disconnected on purpose.
    case disconnected(reason: String?)
}

/// A live connection to one device.
protocol GATTSession: AnyObject, Sendable {
    var peripheralID: UUID { get }
    /// Notifications and disconnection. One consumer at a time.
    func events() -> AsyncStream<GATTSessionEvent>
    /// Discovers every service, characteristic and descriptor.
    func discoverAll() async throws -> [GATTServiceInfo]
    func read(_ characteristicID: String) async throws -> Data
    /// Turns notifications on; values then arrive through `events()`.
    func subscribe(_ characteristicID: String) async throws
    func unsubscribe(_ characteristicID: String)
    func disconnect()
}
