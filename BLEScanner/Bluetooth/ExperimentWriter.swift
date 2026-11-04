import BLECore
import CoreBluetooth
import Foundation
import Synchronization

/// What happened to one write request.
enum WriteResult: Sendable {
    /// The gate refused it; nothing was sent.
    case refused(WriteRefusal)
    /// Sent. `confirmed` is true when the device acknowledged it (write with response).
    case sent(confirmed: Bool, assessment: WriteRiskAssessment, acknowledged: Bool)
    /// Sent (or attempted) and the device or iOS returned an error.
    case failed(WriteFailure, assessment: WriteRiskAssessment, acknowledged: Bool)
}

/// An error from a write, as plain values (iOS's error domain and code).
struct WriteFailure: Sendable, Hashable {
    var domain: String
    var code: Int
    var message: String

    init(_ error: Error) {
        let nsError = error as NSError
        domain = nsError.domain
        code = nsError.code
        message = error.localizedDescription
    }
}

/// Sending bytes to a device. Separate from `BLEScanning`, which stays read-only.
protocol BLEWriting: Sendable {
    /// The write-risk label for a request, worked out from the live connection.
    func assess(_ request: WriteRequest, on session: any GATTSession) async -> WriteRiskAssessment?
    /// The confirmation for exactly one request. Single use.
    func mintToken(for request: WriteRequest, shownLevel: WriteRiskLevel, acknowledged: Bool) -> ConfirmationToken
    func write(_ request: WriteRequest, token: ConfirmationToken?, on session: any GATTSession) async -> WriteResult
    func maximumWriteLength(_ type: WriteType, on session: any GATTSession) async -> Int?
}

/// The only code in the app that sends bytes to a device (the automated
/// read-only check allows the device-write call in this file and no other).
///
/// Every request passes `WriteGate` here, at the point of writing, with facts
/// it fetches itself at that moment: experiment mode on, the device pinned as
/// "My device", the characteristic not a firmware-update channel (unless the
/// owner allowed that), a single-use confirmation token made for this exact
/// request, and the "I understand" tick for risky labels. One request is one
/// write: there is no retry and no loop.
final class ExperimentWriter: BLEWriting {
    private let ledger = Mutex(WriteTokenLedger())
    private let gateState: @Sendable (_ peripheralID: UUID) async -> WriteGateState

    init(gateState: @escaping @Sendable (_ peripheralID: UUID) async -> WriteGateState) {
        self.gateState = gateState
    }

    func mintToken(for request: WriteRequest, shownLevel: WriteRiskLevel, acknowledged: Bool) -> ConfirmationToken {
        ledger.withLock { $0.mint(for: request, shownLevel: shownLevel, acknowledged: acknowledged) }
    }

    func assess(_ request: WriteRequest, on session: any GATTSession) async -> WriteRiskAssessment? {
        guard let info = await liveInfo(request, on: session) else { return nil }
        return assessment(request, info: info, state: await gateState(request.peripheralID))
    }

    func write(_ request: WriteRequest, token: ConfirmationToken?, on session: any GATTSession) async -> WriteResult {
        guard session.peripheralID == request.peripheralID, let info = await liveInfo(request, on: session) else {
            return .refused(.unknownCharacteristic)
        }
        let state = await gateState(request.peripheralID)
        let assessment = assessment(request, info: info, state: state)
        let decision = ledger.withLock {
            WriteGate.check(request, token: token, state: state, assessment: assessment, properties: info.properties, ledger: &$0)
        }
        let issued: ConfirmationToken
        switch decision {
        case .failure(let refusal): return .refused(refusal)
        case .success(let token): issued = token
        }

        do {
            let confirmed: Bool
            if let fake = session as? FakeGATTSession {
                confirmed = try await fake.receive(request)
            } else if let link = session as? CoreBluetoothGATTSession {
                let bytes = request.bytes
                confirmed = try await link.performWrite(request.characteristicID, type: request.writeType) { peripheral, characteristic, type in
                    peripheral.writeValue(bytes, for: characteristic, type: type)
                }
            } else {
                return .refused(.unknownCharacteristic)
            }
            return .sent(confirmed: confirmed, assessment: assessment, acknowledged: issued.acknowledgedUnknownRisk)
        } catch {
            return .failed(WriteFailure(error), assessment: assessment, acknowledged: issued.acknowledgedUnknownRisk)
        }
    }

    func maximumWriteLength(_ type: WriteType, on session: any GATTSession) async -> Int? {
        if let link = session as? CoreBluetoothGATTSession { return await link.maximumWriteLength(type) }
        if session is FakeGATTSession { return type == .withResponse ? 512 : 20 }
        return nil
    }

    // MARK: Facts

    /// The characteristic as the live connection reports it, checked against the request's target.
    private func liveInfo(_ request: WriteRequest, on session: any GATTSession) async -> GATTCharacteristicInfo? {
        let info: GATTCharacteristicInfo?
        if let fake = session as? FakeGATTSession {
            info = fake.characteristicInfo(request.characteristicID)
        } else if let link = session as? CoreBluetoothGATTSession {
            info = await link.characteristicInfo(request.characteristicID)
        } else {
            info = nil
        }
        guard let info, UUIDNames.normalize(info.uuid) == request.target.characteristicUUID else { return nil }
        return info
    }

    private func assessment(_ request: WriteRequest, info: GATTCharacteristicInfo, state: WriteGateState) -> WriteRiskAssessment {
        WriteRiskClassifier.assess(target: request.target, bytes: request.bytes,
                                   name: BluetoothNames.bundled.characteristicName(info.uuid), userDescription: info.userDescription,
                                   knownCommands: state.knownCommands, bulkTransfers: state.bulkTransfers)
    }
}
