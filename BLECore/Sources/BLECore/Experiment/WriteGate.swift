import Foundation

/// The facts the gate needs, read at the moment of the write.
public struct WriteGateState: Sendable, Hashable {
    public var experimentModeOn: Bool
    public var firmwareWritesAllowed: Bool
    /// Every peripheral ID that belongs to a profile marked "My device".
    public var pinnedPeripheralIDs: Set<UUID>
    /// The known commands of the profile being written to.
    public var knownCommands: KnownCommands
    public var bulkTransfers: Set<CharacteristicRef>

    public init(experimentModeOn: Bool, firmwareWritesAllowed: Bool, pinnedPeripheralIDs: Set<UUID>,
                knownCommands: KnownCommands = KnownCommands(), bulkTransfers: Set<CharacteristicRef> = []) {
        self.experimentModeOn = experimentModeOn
        self.firmwareWritesAllowed = firmwareWritesAllowed
        self.pinnedPeripheralIDs = pinnedPeripheralIDs
        self.knownCommands = knownCommands
        self.bulkTransfers = bulkTransfers
    }
}

/// The owner's confirmation of one exact write. Made by the confirmation
/// sheet (or the stepper's Send button), used once, then gone.
public struct ConfirmationToken: Sendable, Hashable {
    public let id: UUID
    public let request: WriteRequest
    /// The label shown when the owner confirmed (for the record only; the gate works it out again).
    public let shownLevel: WriteRiskLevel
    /// The owner ticked "I understand nobody has shown this is safe".
    public let acknowledgedUnknownRisk: Bool
}

/// Why a write was refused before anything was sent.
public enum WriteRefusal: Error, Sendable, Hashable {
    case experimentModeOff
    case notPinned
    case noToken
    case tokenDoesNotMatch
    case tokenAlreadyUsed
    case firmwareBlocked(String)
    case needsAcknowledgement(WriteRiskLevel)
    case writeTypeNotSupported(WriteType)
    case unknownCharacteristic

    public var message: String {
        switch self {
        case .experimentModeOff: "Experiment mode is off. Turn it on in Settings."
        case .notPinned: "This device isn't marked “My device”. Pin it on its page first."
        case .noToken: "The write wasn't confirmed."
        case .tokenDoesNotMatch: "The confirmation was for a different write. Review it again."
        case .tokenAlreadyUsed: "That confirmation was already used. Each write needs its own."
        case .firmwareBlocked(let name): "Blocked: this is a firmware-update channel (\(name)). Writing needs “Allow firmware-update writes” in Settings."
        case .needsAcknowledgement(let level): "“\(level.title)” writes need the “I understand nobody has shown this is safe” box ticked."
        case .writeTypeNotSupported(let type): "This characteristic doesn't accept “\(type.label)”."
        case .unknownCharacteristic: "That characteristic isn't on the connected device."
        }
    }
}

/// Issues and checks confirmation tokens. A token is valid for exactly the
/// request it was made for, and only once.
public struct WriteTokenLedger: Sendable {
    private var outstanding: [UUID: ConfirmationToken] = [:]
    private var used: Set<UUID> = []

    public init() {}

    public mutating func mint(for request: WriteRequest, shownLevel: WriteRiskLevel, acknowledged: Bool) -> ConfirmationToken {
        let token = ConfirmationToken(id: UUID(), request: request, shownLevel: shownLevel, acknowledgedUnknownRisk: acknowledged)
        outstanding[token.id] = token
        return token
    }

    /// Takes the token out of circulation and returns the ledger's own copy
    /// (so a token value assembled elsewhere is worthless).
    mutating func consume(_ token: ConfirmationToken, for request: WriteRequest) -> Result<ConfirmationToken, WriteRefusal> {
        if used.contains(token.id) { return .failure(.tokenAlreadyUsed) }
        guard let issued = outstanding.removeValue(forKey: token.id) else { return .failure(.tokenDoesNotMatch) }
        used.insert(token.id)
        return issued.request == request ? .success(issued) : .failure(.tokenDoesNotMatch)
    }
}

/// The checks every write must pass, at the point of writing. Each one refuses on its own.
public enum WriteGate {
    /// - Parameter properties: what the target characteristic supports, from the live connection.
    public static func check(_ request: WriteRequest, token: ConfirmationToken?, state: WriteGateState,
                             assessment: WriteRiskAssessment, properties: [GATTProperty],
                             ledger: inout WriteTokenLedger) -> Result<ConfirmationToken, WriteRefusal> {
        // The token is consumed first, whatever happens next, so it can never be replayed.
        guard let token else { return .failure(.noToken) }
        let issued: ConfirmationToken
        switch ledger.consume(token, for: request) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let value): issued = value
        }
        guard state.experimentModeOn else { return .failure(.experimentModeOff) }
        guard state.pinnedPeripheralIDs.contains(request.peripheralID) else { return .failure(.notPinned) }
        guard properties.contains(request.writeType.property) else { return .failure(.writeTypeNotSupported(request.writeType)) }
        if assessment.level == .blocked, !state.firmwareWritesAllowed {
            return .failure(.firmwareBlocked(assessment.firmwareEntry ?? "bulk transfer"))
        }
        if assessment.needsAcknowledgement, !issued.acknowledgedUnknownRisk {
            return .failure(.needsAcknowledgement(assessment.level))
        }
        return .success(issued)
    }
}
