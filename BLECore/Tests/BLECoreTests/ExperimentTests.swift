import Foundation
import Testing
@testable import BLECore

private let washer = UUID(uuidString: "9A1F0000-0000-4000-8000-000000000009")!
private let command = CharacteristicRef(serviceUUID: "7E570000-0000-4000-8000-00000000AAAA", characteristicUUID: "7E570002-0000-4000-8000-00000000AAAA")
private let dfu = CharacteristicRef(serviceUUID: "FE59", characteristicUUID: "8EC90003-F315-4F60-9FB8-838830DAEA50")

private func request(_ target: CharacteristicRef = command, bytes: [UInt8] = [0x01], type: WriteType = .withResponse) -> WriteRequest {
    WriteRequest(peripheralID: washer, target: target, characteristicID: "s0.c1", bytes: Data(bytes), writeType: type)
}

private func state(mode: Bool = true, firmware: Bool = false, pinned: Bool = true, known: [KnownCommand] = []) -> WriteGateState {
    WriteGateState(experimentModeOn: mode, firmwareWritesAllowed: firmware, pinnedPeripheralIDs: pinned ? [washer] : [],
                   knownCommands: KnownCommands(known))
}

@Suite struct HexInputTests {
    @Test func acceptsCommonSpellings() throws {
        #expect(try HexInput.parse("01 ff").get() == Data([0x01, 0xFF]))
        #expect(try HexInput.parse("0x01, 0xFF").get() == Data([0x01, 0xFF]))
        #expect(try HexInput.parse("01FF").get() == Data([0x01, 0xFF]))
        #expect(try HexInput.parse(" de:ad-BE ef ").get() == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @Test func refusesWhatIsntWholeBytes() {
        #expect(HexInput.parse("") == .failure(.empty))
        #expect(HexInput.parse("   ") == .failure(.empty))
        #expect(HexInput.parse("1") == .failure(.halfByte))
        #expect(HexInput.parse("01 2") == .failure(.halfByte))
        #expect(HexInput.parse("0g") == .failure(.invalidCharacter("g")))
        #expect(HexInput.parse("01 02 03", maximumLength: 2) == .failure(.tooLong(count: 3, maximum: 2)))
    }
}

@Suite struct FirmwareBlocklistTests {
    @Test func knownFirmwareChannelsMatch() {
        #expect(FirmwareBlocklist.match(dfu)?.name == "Nordic Secure DFU")
        #expect(FirmwareBlocklist.match(CharacteristicRef(serviceUUID: "0000FE59-0000-1000-8000-00805F9B34FB", characteristicUUID: "1234")) != nil)
        #expect(FirmwareBlocklist.match(CharacteristicRef(serviceUUID: "00001530-1212-efde-1523-785feabcd123", characteristicUUID: "1531")) != nil)
        #expect(FirmwareBlocklist.match(CharacteristicRef(serviceUUID: "F000FFC0-0451-4000-B000-000000000000", characteristicUUID: "F000FFC1-0451-4000-B000-000000000000")) != nil)
        #expect(FirmwareBlocklist.match(CharacteristicRef(serviceUUID: "1D14D6EE-FD63-4FA1-BFA4-8F47B42119F0", characteristicUUID: "F7BF3564-FB6D-4E53-88A4-5E37E0326063")) != nil)
        // A firmware characteristic tucked inside some other service.
        #expect(FirmwareBlocklist.match(CharacteristicRef(serviceUUID: "1234", characteristicUUID: "8EC90004-F315-4F60-9FB8-838830DAEA50")) != nil)
        #expect(FirmwareBlocklist.match(command) == nil)
        #expect(FirmwareBlocklist.match(CharacteristicRef(serviceUUID: "180F", characteristicUUID: "2A19")) == nil)
    }
}

@Suite struct WriteRiskTests {
    private func level(_ target: CharacteristicRef = command, bytes: [UInt8] = [0x01], name: String? = nil, description: String? = nil,
                       known: [KnownCommand] = [], bulk: Set<CharacteristicRef> = []) -> WriteRiskAssessment {
        WriteRiskClassifier.assess(target: target, bytes: Data(bytes), name: name, userDescription: description,
                                   knownCommands: KnownCommands(known), bulkTransfers: bulk)
    }

    @Test func eachLabel() {
        let seen = KnownCommand(target: command, bytes: Data([0x01]), source: .capture)
        #expect(level(dfu).level == .blocked)
        #expect(level(bulk: [command]).level == .blocked)
        #expect(level(description: "Factory Reset").level == .suspicious)
        #expect(level(name: "Firmware Revision String").level == .suspicious)
        #expect(level().level == .neverSeen)
        #expect(level(bytes: [0x02], known: [seen]).level == .newValue)
        #expect(level(known: [seen]).level == .seenExactly)
        // Known commands for *other* characteristics don't help this one.
        let elsewhere = KnownCommand(target: CharacteristicRef(serviceUUID: "AAAA", characteristicUUID: "BBBB"), bytes: Data([0x01]))
        #expect(level(known: [elsewhere]).level == .neverSeen)
    }

    @Test func mostWorryingWinsButReassuranceIsShown() {
        let seen = KnownCommand(target: command, bytes: Data([0x01]), source: .capture)
        let result = level(description: "reset", known: [seen])
        #expect(result.level == .suspicious)
        #expect(result.reassurance.contains { $0.contains("exact value") })
        #expect(result.needsAcknowledgement)
    }

    @Test func riskyWordsMatchWholeWordsForShortOnes() {
        #expect(level(description: "Key exchange").level == .suspicious)
        #expect(level(description: "Keyboard layout").level == .neverSeen)
        #expect(level(description: "Calibration offset").level == .suspicious)
        #expect(level(description: "OTA control").level == .suspicious)
        #expect(level(description: "Rotation speed").level == .neverSeen)   // contains "ota" inside a word
    }

    @Test func acknowledgementNeededForUnknownAndWorse() {
        #expect(WriteRiskLevel.blocked.needsAcknowledgement)
        #expect(WriteRiskLevel.suspicious.needsAcknowledgement)
        #expect(WriteRiskLevel.neverSeen.needsAcknowledgement)
        #expect(!WriteRiskLevel.newValue.needsAcknowledgement)
        #expect(!WriteRiskLevel.seenExactly.needsAcknowledgement)
    }
}

/// E2 "done when": each gate check refuses a write on its own, and tokens are single-use and tied to one request.
@Suite struct WriteGateTests {
    private func check(_ request: WriteRequest, token: ConfirmationToken?, state: WriteGateState,
                       ledger: inout WriteTokenLedger, properties: [GATTProperty] = [.write, .writeWithoutResponse]) -> Result<ConfirmationToken, WriteRefusal> {
        let assessment = WriteRiskClassifier.assess(target: request.target, bytes: request.bytes, name: nil, userDescription: nil,
                                                    knownCommands: state.knownCommands)
        return WriteGate.check(request, token: token, state: state, assessment: assessment, properties: properties, ledger: &ledger)
    }

    @Test func allChecksPassing() {
        var ledger = WriteTokenLedger()
        let r = request()
        let token = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect((try? check(r, token: token, state: state(), ledger: &ledger).get()) != nil)
    }

    @Test func refusedWhenModeOff() {
        var ledger = WriteTokenLedger()
        let r = request()
        let token = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect(check(r, token: token, state: state(mode: false), ledger: &ledger) == .failure(.experimentModeOff))
    }

    @Test func refusedWhenNotPinned() {
        var ledger = WriteTokenLedger()
        let r = request()
        let token = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect(check(r, token: token, state: state(pinned: false), ledger: &ledger) == .failure(.notPinned))
    }

    @Test func refusedWhenFirmwareChannelUnlessAllowed() {
        var ledger = WriteTokenLedger()
        let r = request(dfu)
        let token = ledger.mint(for: r, shownLevel: .blocked, acknowledged: true)
        #expect(check(r, token: token, state: state(), ledger: &ledger) == .failure(.firmwareBlocked("Nordic Secure DFU")))
        // With the second setting on it passes, but only with the tick-box too.
        let ticked = ledger.mint(for: r, shownLevel: .blocked, acknowledged: true)
        #expect((try? check(r, token: ticked, state: state(firmware: true), ledger: &ledger).get()) != nil)
        let unticked = ledger.mint(for: r, shownLevel: .blocked, acknowledged: false)
        #expect(check(r, token: unticked, state: state(firmware: true), ledger: &ledger) == .failure(.needsAcknowledgement(.blocked)))
    }

    @Test func refusedWithoutToken() {
        var ledger = WriteTokenLedger()
        #expect(check(request(), token: nil, state: state(), ledger: &ledger) == .failure(.noToken))
    }

    @Test func refusedWhenRiskyWriteNotAcknowledged() {
        var ledger = WriteTokenLedger()
        let r = request()
        let token = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: false)
        #expect(check(r, token: token, state: state(), ledger: &ledger) == .failure(.needsAcknowledgement(.neverSeen)))
        // A write the device's own app is known to send doesn't need the tick-box.
        let known = state(known: [KnownCommand(target: command, bytes: Data([0x01]))])
        let plain = ledger.mint(for: r, shownLevel: .seenExactly, acknowledged: false)
        #expect((try? check(r, token: plain, state: known, ledger: &ledger).get()) != nil)
    }

    @Test func tokenOnlyFitsItsOwnRequestAndOnlyOnce() {
        var ledger = WriteTokenLedger()
        let r = request()
        let token = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect(check(request(bytes: [0x02]), token: token, state: state(), ledger: &ledger) == .failure(.tokenDoesNotMatch))
        // Trying it on the wrong request burned it.
        #expect(check(r, token: token, state: state(), ledger: &ledger) == .failure(.tokenAlreadyUsed))

        let fresh = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect((try? check(r, token: fresh, state: state(), ledger: &ledger).get()) != nil)
        #expect(check(r, token: fresh, state: state(), ledger: &ledger) == .failure(.tokenAlreadyUsed))

        // A token value made outside the ledger is worthless.
        var other = WriteTokenLedger()
        let forged = other.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect(check(r, token: forged, state: state(), ledger: &ledger) == .failure(.tokenDoesNotMatch))
    }

    @Test func refusedWhenWriteTypeUnsupported() {
        var ledger = WriteTokenLedger()
        let r = request(type: .withoutResponse)
        let token = ledger.mint(for: r, shownLevel: .neverSeen, acknowledged: true)
        #expect(check(r, token: token, state: state(), ledger: &ledger, properties: [.write]) == .failure(.writeTypeNotSupported(.withoutResponse)))
    }

    @Test func writeTypesInPreferenceOrder() {
        #expect(WriteType.supported(by: [.read, .writeWithoutResponse, .write]) == [.withResponse, .withoutResponse])
        #expect(WriteType.supported(by: [.writeWithoutResponse]) == [.withoutResponse])
        #expect(WriteType.supported(by: [.read, .notify]).isEmpty)
    }
}

@Suite struct SnapshotComparisonTests {
    @Test func onlyChangedCharacteristicsAndBytes() {
        let status = CharacteristicRef(serviceUUID: "AAAA", characteristicUUID: "0001")
        let model = CharacteristicRef(serviceUUID: "AAAA", characteristicUUID: "0002")
        let fresh = CharacteristicRef(serviceUUID: "AAAA", characteristicUUID: "0003")
        let before = ValueSnapshot(takenAt: Date(), label: .beforeButton, peripheralID: washer, values: [
            .init(target: status, data: Data([0x01, 0x00, 0x10])), .init(target: model, data: Data("WM7".utf8)),
            .init(target: fresh, data: nil, error: "Not permitted"),
        ])
        let after = ValueSnapshot(takenAt: Date(), label: .afterButton, peripheralID: washer, values: [
            .init(target: status, data: Data([0x01, 0x02, 0x10])), .init(target: model, data: Data("WM7".utf8)),
            .init(target: fresh, data: Data([0x05])),
        ])
        let changes = SnapshotComparison.compare(before, after)
        #expect(changes.map(\.target) == [status, fresh])
        #expect(changes[0].changedIndices == [1])
        #expect(changes[0].summary == "1 byte changed")
        #expect(changes[1].summary == "Now readable")
        #expect(SnapshotComparison.changedBytes(Data([1, 2]), Data([1, 2, 3])) == [2])
    }

    @Test func instanceIndexSeparatesRepeatedUUIDs() {
        let services = [GATTServiceInfo(id: "s0", uuid: "AAAA", isPrimary: true, characteristics: [
            GATTCharacteristicInfo(id: "s0.c0", uuid: "0001", properties: [.read]),
            GATTCharacteristicInfo(id: "s0.c1", uuid: "0001", properties: [.read]),
            GATTCharacteristicInfo(id: "s0.c2", uuid: "0002", properties: [.write]),
        ])]
        let refs = CharacteristicRef.refs(in: services)
        #expect(refs["s0.c0"]?.instanceIndex == 0)
        #expect(refs["s0.c1"]?.instanceIndex == 1)
        #expect(refs["s0.c2"] == CharacteristicRef(serviceUUID: "AAAA", characteristicUUID: "0002"))
    }
}

/// E5 "done when": the value modes, one write per tap, and follow-the-trace.
@Suite struct StepperTests {
    @Test func valueModes() {
        #expect(StepperMode.countUp(from: 0xFD).values == [Data([0xFD]), Data([0xFE]), Data([0xFF])])
        #expect(StepperMode.countUp(from: 0).values.count == 256)
        #expect(StepperMode.bitWalk(byteCount: 1).values == [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80].map { Data([$0]) })
        #expect(StepperMode.bitWalk(byteCount: 2).values[8] == Data([0x00, 0x01]))
        #expect(StepperMode.list([Data([0xAA]), Data(), Data([0xBB, 0xCC])]).values == [Data([0xAA]), Data([0xBB, 0xCC])])
    }

    @Test func oneSendPerTapAndNeverTwiceForOneValue() {
        var session = StepperSession(mode: .countUp(from: 0))
        #expect(!session.canSend(needsAcknowledgement: true))       // needs the tick first
        session.setAcknowledged(true)
        let first = session.markSent(needsAcknowledgement: true)
        let doubleTap = session.markSent(needsAcknowledgement: true)
        #expect(first)
        #expect(!doubleTap)                                          // a double-tap sends nothing
        #expect(session.sendCount == 1)
        session.next()
        #expect(session.current == Data([0x01]))
        #expect(!session.acknowledged)                               // moving clears the tick
        let second = session.markSent(needsAcknowledgement: false)
        #expect(second)
        session.back()
        #expect(session.currentWasSent)
        #expect(!session.canSend(needsAcknowledgement: false))
        session.next()
        session.next()
        session.stop()
        #expect(!session.canSend(needsAcknowledgement: false))
        #expect(session.sendCount == 2)
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func trace() -> [TraceStepValue] {
        [
            TraceStepValue(index: 0, timestamp: start, operation: .subscribe, handle: 0x0E, target: command, bytes: Data()),
            TraceStepValue(index: 1, timestamp: start + 1, operation: .writeRequest, handle: 0x10, target: command, bytes: Data([0xA0])),
            TraceStepValue(index: 2, timestamp: start + 1.1, operation: .notification, handle: 0x0E, target: command, bytes: Data([0x00])),
            TraceStepValue(index: 3, timestamp: start + 2, operation: .writeCommand, handle: 0x12, target: nil, bytes: Data([0x01])),
            TraceStepValue(index: 4, timestamp: start + 3, operation: .writeRequest, handle: 0x10, target: command, bytes: Data([0x02])),
            TraceStepValue(index: 5, timestamp: start + 4, operation: .writeRequest, handle: 0x10, target: command, bytes: Data([0x03])),
        ]
    }

    @Test func followTheTraceInOrderWithVisibleSkipsAndStopOnError() {
        var follower = TraceFollower(steps: trace().shuffled())
        #expect(follower.current?.index == 0)
        #expect(!follower.canSendCurrent)
        follower.advancePastNonWrite()
        #expect(follower.canSendCurrent)
        follower.recordWrite(error: nil)                     // step 1 sent
        follower.advancePastNonWrite()                       // step 2: the notification
        #expect(follower.current?.isUnmapped == true)        // step 3 has no characteristic: can't be sent
        #expect(!follower.canSendCurrent)
        follower.skip()
        #expect(follower.skippedCount == 1)
        follower.recordWrite(error: "Write not permitted")   // step 4 fails
        #expect(follower.isStopped)
        #expect(follower.current == nil)
        #expect(follower.states[4] == .failed("Write not permitted"))
        #expect(follower.states[5] == nil)                   // step 5 never reached
    }

    @Test func traceWritesBecomeKnownCommands() {
        let known = KnownCommands(trace: trace())
        #expect(known.commands.count == 3)                   // the unmapped write is left out
        #expect(known.commands.allSatisfy { $0.source == .capture })
        let assessment = WriteRiskClassifier.assess(target: command, bytes: Data([0xA0]), name: nil, userDescription: nil, knownCommands: known)
        #expect(assessment.level == .seenExactly)
    }

    @Test func bulkTransferDetection() {
        let firmware = CharacteristicRef(serviceUUID: "AAAA", characteristicUUID: "F00D")
        var steps = (0..<60).map { TraceStepValue(index: $0, timestamp: start + Double($0), operation: .writeCommand, handle: 0x20,
                                                  target: firmware, bytes: Data(repeating: 0xAB, count: 180)) }
        #expect(BulkTransferDetector.bulkTargets(in: steps) == [firmware])
        // A normal conversation (short writes) isn't flagged.
        steps = (0..<60).map { TraceStepValue(index: $0, timestamp: start + Double($0), operation: .writeRequest, handle: 0x10,
                                              target: command, bytes: Data([UInt8($0)])) }
        #expect(BulkTransferDetector.bulkTargets(in: steps).isEmpty)
    }
}

@Suite struct ExperimentRecordTests {
    @Test func errorsAreExplained() {
        let outcome = ExperimentRecord.Outcome(succeeded: false, confirmed: false, errorDomain: "CBATTErrorDomain", errorCode: 3)
        #expect(outcome.title == "Write not permitted")
        #expect(DeviceErrorExplainer.explain(domain: "CBATTErrorDomain", code: 5)?.meaning.contains("pair") == true)
        #expect(DeviceErrorExplainer.explain(domain: "CBATTErrorDomain", code: 0x85)?.name == "Device-specific error 0x85")
        #expect(DeviceErrorExplainer.explain(domain: "CBErrorDomain", code: 7)?.name == "Peripheral disconnected")
        #expect(DeviceErrorExplainer.explain(domain: "Other", code: 1) == nil)
    }

    @Test func oldProfileCoreStillDecodes() throws {
        let old = #"{"notes":"","isStarred":true,"dismissedMergeIDs":[],"dismissedAddresses":[]}"#
        let core = try JSONDecoder().decode(ProfileCore.self, from: Data(old.utf8))
        #expect(core.isStarred && !core.isPinned && core.knownCommands.isEmpty)
    }

    @Test func mergingPinnedWithUnpinnedDefaultsToUnpinned() {
        let pinned = ProfileCore(isPinned: true, knownCommands: [KnownCommand(target: command, bytes: Data([1]))])
        let merged = ProfileCore.merged(survivor: pinned, absorbed: ProfileCore(), absorbedLabel: "x")
        #expect(!merged.isPinned)
        #expect(merged.knownCommands.count == 1)
        #expect(ProfileCore.merged(survivor: pinned, absorbed: ProfileCore(isPinned: true), absorbedLabel: "x").isPinned)
        #expect(merged.undoingMerge(before: pinned, after: merged).isPinned)
    }
}
