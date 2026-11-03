import BLECore
import Foundation
import Observation
import SwiftUI
import UIKit

/// Wires the layers together and owns app-wide state. Views read it from the environment.
@MainActor @Observable
final class AppModel {
    let scanner: any BLEScanning
    let persistence: Persistence
    let live = LiveDeviceStore()
    let location = LocationProvider()
    let recorder: SightingRecorder
    /// True in the Simulator (no Bluetooth there), where pretend devices are shown.
    let usesFakeScanner: Bool

    private(set) var scannerState: ScannerState = .unknown
    private(set) var isScanning = false
    /// The owner paused scanning with the toolbar button.
    private(set) var isPausedByOwner = false
    /// Bumped whenever data changes because of something the owner did, so open screens reload.
    private(set) var dataVersion = 0

    var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: "keepScreenAwake")
            applyIdleTimer()
        }
    }

    /// Combine peripheral IDs that are one device changing its address (see `RotationLinker`).
    var followAddressChanges: Bool {
        didSet {
            UserDefaults.standard.set(followAddressChanges, forKey: "followAddressChanges")
            Task { [recorder, followAddressChanges] in await recorder.setLinkingEnabled(followAddressChanges) }
        }
    }

    private var stateTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?

    static func make() async throws -> AppModel {
        let arguments = ProcessInfo.processInfo.arguments
        let persistence = try await Persistence.make(inMemory: arguments.contains("-inMemoryStore"))
        let inSimulator = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil
        let useFake = inSimulator || arguments.contains("-fakeScanner")
        return AppModel(scanner: useFake ? FakeScanner() : CoreBluetoothScanner(), persistence: persistence, usesFakeScanner: useFake)
    }

    init(scanner: any BLEScanning, persistence: Persistence, usesFakeScanner: Bool) {
        self.scanner = scanner
        self.persistence = persistence
        self.usesFakeScanner = usesFakeScanner
        keepScreenAwake = UserDefaults.standard.object(forKey: "keepScreenAwake") as? Bool ?? true
        let follow = UserDefaults.standard.object(forKey: "followAddressChanges") as? Bool ?? true
        followAddressChanges = follow
        var linking = RotationLinker.Settings()
        linking.isEnabled = follow
        recorder = SightingRecorder(persistence: persistence, live: live, location: location, linking: linking)
    }

    func launch() async {
        stateTask = Task { [scanner] in
            for await state in scanner.stateUpdates() { self.scannerState = state }
        }
        // Load the big lookup tables off the main thread before they are needed.
        Task.detached(priority: .utility) {
            _ = BluetoothNames.bundled.companies.count
            _ = OUILookup.bundled.count
        }
        _ = try? await persistence.runMaintenance()
        maintenanceTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                if let result = try? await self.persistence.runMaintenance(), result.profilesPruned > 0 { self.dataChanged() }
            }
        }
        await startScanning()
    }

    // MARK: Scanning

    func startScanning() async {
        guard !isScanning else { return }
        isScanning = true
        await recorder.start(scanner.discoveries())
        scanner.startScanning()
        location.start()
        applyIdleTimer()
    }

    func stopScanning() async {
        guard isScanning else { return }
        isScanning = false
        scanner.stopScanning()
        location.stop()
        await recorder.stop()
        applyIdleTimer()
    }

    func toggleScanning() async {
        isPausedByOwner = isScanning
        if isScanning { await stopScanning() } else { await startScanning() }
    }

    /// Scanning only runs in the foreground (v1), so stop when the app leaves the screen.
    func scenePhaseChanged(_ phase: ScenePhase) {
        Task {
            switch phase {
            case .active: if !isPausedByOwner { await startScanning() }
            case .background: await stopScanning()
            default: break
            }
        }
    }

    /// The finder is on screen: keep the screen on whatever the setting says.
    var isFinding = false {
        didSet { applyIdleTimer() }
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (keepScreenAwake && isScanning) || isFinding
    }

    // MARK: Data changes

    /// Call after the owner changes data. Reloads open screens and the live badges.
    func dataChanged() {
        dataVersion += 1
        Task { await recorder.refreshBadges() }
    }

    func setOpenProfile(_ profileID: UUID?) {
        Task { await recorder.setOpenProfile(profileID) }
    }

    /// Runs a database action and reports an error message (nil on success).
    @discardableResult
    func perform(_ action: @Sendable (Persistence) async throws -> Void) async -> String? {
        do {
            try await action(persistence)
            dataChanged()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
