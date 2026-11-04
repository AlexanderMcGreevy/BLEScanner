import Foundation
import Testing
@testable import BLECore

@Suite struct PresenceTimelineTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Stage 7 "done when": time the app was not scanning shows as "not scanning", not "absent".
    @Test func notScanningIsNotAbsent() {
        // Scanning 0–60 min and 120–180 min. Device seen 10–20 min only.
        let sessions = [DateInterval(start: t0, duration: 3600), DateInterval(start: t0 + 7200, duration: 3600)]
        let sightings = stride(from: 600.0, through: 1200, by: 120).map { t0 + $0 }
        let segments = PresenceTimeline.build(sightings: sightings, sessions: sessions,
                                              range: DateInterval(start: t0, duration: 3 * 3600),
                                              presenceTolerance: 300, sessionGapTolerance: 120)
        #expect(segments.map(\.kind) == [.absent, .present, .absent, .notScanning, .absent])
        let gap = segments.first { $0.kind == .notScanning }!
        #expect(gap.interval.start == t0 + 3600)
        #expect(gap.interval.end == t0 + 7200)
        let present = segments.first { $0.kind == .present }!
        #expect(present.interval.start == t0 + 540)
        #expect(present.interval.end == t0 + 1260)
    }

    @Test func shortSessionGapsAreIgnored() {
        let sessions = [DateInterval(start: t0, duration: 600), DateInterval(start: t0 + 660, duration: 600)]
        let segments = PresenceTimeline.build(sightings: [], sessions: sessions,
                                              range: DateInterval(start: t0, duration: 1260),
                                              presenceTolerance: 300, sessionGapTolerance: 120)
        #expect(segments.map(\.kind) == [.absent])
    }

    @Test func splitsAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let midnight = calendar.startOfDay(for: t0) + 24 * 3600
        let segment = PresenceTimeline.Segment(kind: .absent, interval: DateInterval(start: midnight - 3600, end: midnight + 3600))
        let days = PresenceTimeline.splitByDay([segment], calendar: calendar)
        #expect(days.count == 2)
        #expect(days[0].segments[0].interval.end == midnight)
    }
}

@Suite struct AddressFinderTests {
    // A tiny vendor table so the tests do not depend on the full IEEE list.
    let oui = OUILookup(table: [0x000393: "Apple, Inc.", 0x009EC8: "Xiaomi Communications Co Ltd"])
    let names = BluetoothNames(companies: [0x004C: "Apple, Inc.", 0x038F: "Xiaomi Inc.", 0xEC88: "Somebody Else"])

    /// P2.2 "done when": on fixture payloads the finder reports the expected
    /// candidates with the right confidence label.
    @Test func reversedVendorAddressInManufacturerData() {
        // Xiaomi company ID 0x038F, then the address 00:9E:C8:12:34:56 stored little-endian.
        let data = Data([0x8F, 0x03, 0x01, 0x56, 0x34, 0x12, 0xC8, 0x9E, 0x00, 0x07])
        let candidates = AddressFinder.candidates(in: [AdvertisementSnapshot(manufacturerData: data)], names: names, oui: oui)
        let match = candidates.first { $0.display == "00:9E:C8:12:34:56" }
        #expect(match != nil)
        #expect(match?.confidence == .likely)
        #expect(match?.reversedInField == true)
        #expect(match?.byteRange == 3..<9)
        #expect(match?.vendor == "Xiaomi Communications Co Ltd")
        #expect(match?.inferredType == .public)
    }

    @Test func vendorThatDisagreesNeedsRepeatedSightings() {
        let data = Data([0x88, 0xEC, 0x00, 0x03, 0x93, 0xAB, 0xCD, 0xEF])   // Apple prefix inside a non-Apple payload
        let once = AddressFinder.candidates(in: [AdvertisementSnapshot(manufacturerData: data)], names: names, oui: oui)
        #expect(once.isEmpty)
        let snapshots = Array(repeating: AdvertisementSnapshot(manufacturerData: data), count: 3)
        let thrice = AddressFinder.candidates(in: snapshots, names: names, oui: oui)
        #expect(thrice.first { $0.display == "00:03:93:AB:CD:EF" }?.confidence == .possible)
    }

    @Test func randomStaticThatStaysPutIsPossible() {
        // Bytes 2-7 look like a random static address (top bits 11) and stay fixed while byte 8 changes.
        let snapshots = (0..<4).map { i in
            AdvertisementSnapshot(manufacturerData: Data([0x88, 0xEC, 0xD1, 0x22, 0x33, 0x44, 0x55, 0x66, UInt8(i)]))
        }
        let candidates = AddressFinder.candidates(in: snapshots, names: names, oui: oui)
        let match = candidates.first { $0.display == "D1:22:33:44:55:66" }
        #expect(match?.confidence == .possible)
        #expect(match?.inferredType == .randomStatic)
        #expect(candidates.allSatisfy { $0.confidence != .likely })
    }

    @Test func nameSuffixIsPartial() {
        let candidates = AddressFinder.candidates(in: [AdvertisementSnapshot(localName: "Govee_H5075_9C1A")], names: names, oui: oui)
        #expect(candidates.count == 1)
        #expect(candidates[0].confidence == .partial)
        #expect(candidates[0].display == "··:··:··:··:9C:1A")
        #expect(candidates[0].source == .foundInName)
    }

    @Test func fullAddressInNameText() {
        let candidates = AddressFinder.candidates(in: [AdvertisementSnapshot(localName: "Sensor 00:9E:C8:01:02:03")], names: names, oui: oui)
        #expect(candidates.first?.display == "00:9E:C8:01:02:03")
        #expect(candidates.first?.confidence == .possible)
    }

    @Test func noiseProducesNothing() {
        let snapshots = [AdvertisementSnapshot(localName: "Living Room", manufacturerData: Data([0x4C, 0x00, 0x10, 0x05, 0x01, 0x18, 0x00, 0x00, 0x00, 0x00]))]
        #expect(AddressFinder.candidates(in: snapshots, names: names, oui: oui).isEmpty)
    }

    @Test func findsAddressInReadValue() {
        let text = Data("MAC 00:03:93:10:20:30".utf8)
        let candidates = AddressFinder.candidates(inValue: text, field: "Characteristic 2A25", companyName: "Apple, Inc.",
                                                  localName: nil, oui: oui)
        #expect(candidates.first?.display == "00:03:93:10:20:30")
        #expect(candidates.first?.source == .foundInReadableValue)
    }

    @Test func bundledOUIListLoads() {
        #expect(OUILookup.bundled.count > 30000)
        #expect(OUILookup.bundled.vendor(for: [0x00, 0x03, 0x93]) == "Apple, Inc.")
        #expect(OUILookup.bundled.vendor(for: [0x02, 0x03, 0x93]) == nil)   // locally administered
    }

    @Test func addressTypeBits() {
        #expect(AddressType.randomSubtype(mostSignificantByte: 0xC5) == .randomStatic)
        #expect(AddressType.randomSubtype(mostSignificantByte: 0x45) == .resolvablePrivate)
        #expect(AddressType.randomSubtype(mostSignificantByte: 0x05) == .nonResolvablePrivate)
        #expect(BluetoothAddress(string: "aa-bb-cc-dd-ee-ff")?.description == "AA:BB:CC:DD:EE:FF")
    }
}

@Suite struct ExportTests {
    static func sampleDocument() -> BackupDocument {
        let t = Date(timeIntervalSince1970: 1_800_000_000.125)
        let payload = AdvertisementSnapshot(localName: "Thermo, \"Kitchen\"", manufacturerData: Data([0x88, 0xEC, 1, 2]),
                                            serviceUUIDs: ["181A"], txPowerLevel: -4, isConnectable: true)
        let peripheral = UUID()
        let profile = BackupProfile(
            id: UUID(), core: ProfileCore(nickname: "Kitchen", notes: "line 1\nline 2", isStarred: true),
            categoryGuess: .sensor, fingerprint: Fingerprint(snapshot: payload), firstSeen: t, lastSeen: t + 60,
            sightingCount: 2, peripheralIDs: [peripheral],
            addresses: [BackupAddress(id: UUID(), address: "00:03:93:10:20:30", type: .public, source: .foundInBroadcast,
                                      confidence: .likely, recordedAt: t, detail: "Manufacturer data bytes 2–7")],
            savedLogs: [BackupSavedLog(id: UUID(), serviceUUID: "180F", characteristicUUID: "2A19", savedAt: t,
                                       entries: [LogEntry(timestamp: t, value: Data([0x5F]))])],
            sightings: [
                BackupSighting(peripheralID: peripheral, timestamp: t, rssi: -60, latitude: 42.34, longitude: -71.09,
                               horizontalAccuracy: 65, payloadHash: payload.payloadHash),
                BackupSighting(peripheralID: peripheral, timestamp: t + 60, rssi: -70, payloadHash: payload.payloadHash),
            ])
        return BackupDocument(exportedAt: t, profiles: [profile], payloads: [payload.payloadHash: payload],
                              scanSessions: [BackupScanSession(id: UUID(), start: t, end: t + 120)])
    }

    @Test func jsonRoundTrip() throws {
        let document = Self.sampleDocument()
        let data = try document.encoded()
        let decoded = try BackupDocument.decode(data)
        #expect(decoded == document)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"schemaVersion\" : 2"))
        #expect(text.contains("2027-01-15T08:00:00.125Z"))
    }

    @Test func newerSchemaIsRejected() throws {
        var document = Self.sampleDocument()
        document.schemaVersion = 99
        let data = try BackupCoding.encoder().encode(document)
        #expect(throws: BackupError.self) { try BackupDocument.decode(data) }
    }

    @Test func csvHasOneRowPerSightingAndEscapes() {
        let csv = SightingsCSV.make(from: Self.sampleDocument())
        let lines = csv.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("profile_id,nickname,name"))
        #expect(csv.contains("\"Thermo, \"\"Kitchen\"\"\""))
        #expect(csv.contains("0xEC88"))
        #expect(csv.contains("88EC0102"))
        #expect(SightingsCSV.escape("plain") == "plain")
    }
}

@Suite struct ReadOnlyRuleTests {
    /// The forbidden text is assembled at runtime so this file passes its own check.
    static let forbidden = "write" + "Value("
    /// The one file allowed to send bytes to a device (experiment mode).
    static let allowedFile = "ExperimentWriter.swift"

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Swift files under `folders` that contain a device write, except the allowed one.
    static func offenders(in folders: [URL]) throws -> (checked: Int, offenders: [String]) {
        var checked = 0
        var offenders: [String] = []
        for folder in folders {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
            while let url = files?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                checked += 1
                if url.lastPathComponent != allowedFile, try String(contentsOf: url, encoding: .utf8).contains(forbidden) {
                    offenders.append(url.lastPathComponent)
                }
            }
        }
        return (checked, offenders)
    }

    /// Writing to a device happens in exactly one file, ExperimentWriter, behind
    /// experiment mode's gate (anti-goal 6 of the experiment-mode spec).
    @Test func onlyExperimentWriterWritesToDevices() throws {
        let appSources = Self.repoRoot.appendingPathComponent("BLEScanner")
        #expect(FileManager.default.fileExists(atPath: appSources.path), "App sources not found at \(appSources.path)")
        let result = try Self.offenders(in: [appSources, Self.repoRoot.appendingPathComponent("BLECore/Sources")])
        #expect(result.checked > 10)
        #expect(result.offenders.isEmpty, "Found a device write outside \(Self.allowedFile): \(result.offenders)")
    }

    /// E1 "done when": a stray write in any other file makes the check fail.
    @Test func strayWriteIsCaught() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "peripheral.\(Self.forbidden)data, for: c, type: .withResponse)".write(
            to: folder.appendingPathComponent("Sneaky.swift"), atomically: true, encoding: .utf8)
        try "peripheral.\(Self.forbidden)data, for: c, type: .withResponse)".write(
            to: folder.appendingPathComponent(Self.allowedFile), atomically: true, encoding: .utf8)
        #expect(try Self.offenders(in: [folder]).offenders == ["Sneaky.swift"])
    }
}
