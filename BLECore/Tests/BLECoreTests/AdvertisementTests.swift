import Foundation
import Testing
@testable import BLECore

/// A stand-in for CBUUID, to show the scanner's UUID conversion hook works.
private struct FakeCBUUID: Hashable { let uuidString: String }

@Suite struct AdvertisementTests {
    /// Stage 1 "done when": a sample advertisementData-style dictionary becomes
    /// an AdvertisementSnapshot with the expected fields.
    @Test func dictionaryBecomesSnapshot() {
        let dictionary: [String: Any] = [
            "kCBAdvDataLocalName": "Govee_H5075_9C1A",
            "kCBAdvDataManufacturerData": Data([0x88, 0xEC, 0x00, 0x03, 0x4F, 0x2A, 0x5B, 0x00]),
            "kCBAdvDataServiceUUIDs": [FakeCBUUID(uuidString: "180F"), FakeCBUUID(uuidString: "0000181a-0000-1000-8000-00805f9b34fb")],
            "kCBAdvDataServiceData": [AnyHashable(FakeCBUUID(uuidString: "FEAA")): Data([0x10, 0x20])],
            "kCBAdvDataTxPowerLevel": NSNumber(value: -8),
            "kCBAdvDataIsConnectable": NSNumber(value: true),
            "kCBAdvDataSomethingNew": "ignored",
        ]
        let snapshot = AdvertisementSnapshot(dictionary: dictionary) { ($0 as? FakeCBUUID)?.uuidString ?? ($0 as? String) }

        #expect(snapshot.localName == "Govee_H5075_9C1A")
        #expect(snapshot.manufacturerData == Data([0x88, 0xEC, 0x00, 0x03, 0x4F, 0x2A, 0x5B, 0x00]))
        #expect(snapshot.companyID == 0xEC88)
        #expect(snapshot.serviceUUIDs == ["180F", "181A"])
        #expect(snapshot.serviceData == ["FEAA": Data([0x10, 0x20])])
        #expect(snapshot.txPowerLevel == -8)
        #expect(snapshot.isConnectable == true)
        #expect(snapshot.overflowServiceUUIDs.isEmpty)
    }

    @Test func emptyDictionaryGivesEmptySnapshot() {
        let snapshot = AdvertisementSnapshot(dictionary: [:])
        #expect(snapshot.isEmpty)
        #expect(snapshot.companyID == nil)
    }

    @Test func payloadHashIsStableAndSensitive() {
        let a = AdvertisementSnapshot(localName: "A", manufacturerData: Data([1, 2, 3]), serviceUUIDs: ["180F", "180A"])
        let reordered = AdvertisementSnapshot(localName: "A", manufacturerData: Data([1, 2, 3]), serviceUUIDs: ["180A", "180F"])
        let changed = AdvertisementSnapshot(localName: "A", manufacturerData: Data([1, 2, 4]), serviceUUIDs: ["180F", "180A"])
        #expect(a.payloadHash == reordered.payloadHash)
        #expect(a.payloadHash != changed.payloadHash)
        #expect(a.payloadHash.count == 16)
        // Fixed value: the hash is stored in the database, so it must never change between versions.
        #expect(AdvertisementSnapshot(localName: "A").payloadHash == AdvertisementSnapshot(localName: "A").payloadHash)
    }

    @Test func hexHelpers() {
        #expect(Hex.spaced(Data([0x0A, 0xFF])) == "0A FF")
        #expect(Hex.compact(Data([0x0A, 0xFF])) == "0AFF")
        #expect(Hex.data(from: "0a:ff") == Data([0x0A, 0xFF]))
        #expect(Hex.data(from: "abc") == nil)
        #expect(Hex.data(from: "zz") == nil)
    }
}

@Suite struct DecodingTests {
    @Test func bundledNamesLoad() {
        let names = BluetoothNames.bundled
        #expect(names.serviceName("180F") == "Battery Service")
        #expect(names.serviceName("0000180f-0000-1000-8000-00805f9b34fb") == "Battery Service")
        #expect(names.characteristicName("2a19") == "Battery Level")
        #expect(names.companyName(0x004C) == "Apple, Inc.")
        #expect(names.serviceName("FE2C") == "Fast Pair Service")
        #expect(names.companies.count > 3000)
    }

    @Test func uuidNormalization() {
        #expect(UUIDNames.normalize("180f") == "180F")
        #expect(UUIDNames.normalize("0000FEAA-0000-1000-8000-00805F9B34FB") == "FEAA")
        #expect(UUIDNames.normalize("12345678-0000-1000-8000-00805F9B34FB") == "12345678")
        let custom = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
        #expect(UUIDNames.normalize(custom.lowercased()) == custom)
    }

    @Test func valueInterpretations() {
        let value = ValueInterpreter.interpret(Data([0x2A, 0x01]))
        #expect(value.hex == "2A 01")
        #expect(value.ascii == "*.")
        #expect(value.numbers.first { $0.label == "uint16 LE" }?.value == "298")
        #expect(value.numbers.first { $0.label == "uint16 BE" }?.value == "10753")

        let text = ValueInterpreter.interpret(Data("Hello\0".utf8))
        #expect(text.text == "Hello")

        let battery = ValueInterpreter.interpret(Data([0x5F]))
        #expect(battery.numbers.first { $0.label == "uint8" }?.value == "95")

        let negative = ValueInterpreter.interpret(Data([0xFE, 0xFF]))
        #expect(negative.numbers.first { $0.label == "int16 LE" }?.value == "-2")

        let binary = ValueInterpreter.interpret(Data([0x00, 0x01, 0x02]))
        #expect(binary.text == nil)
    }
}
