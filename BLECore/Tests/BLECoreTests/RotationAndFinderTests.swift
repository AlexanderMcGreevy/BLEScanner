import Foundation
import Testing
@testable import BLECore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

/// Apple "Nearby Info" broadcast with rotating bytes, like an iPhone's.
private func iphone(_ seed: UInt8) -> AdvertisementSnapshot {
    AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x10, 0x05, 0x1B, 0x18, seed, seed &* 7, 0x44]), isConnectable: false)
}

private extension RotationLinker {
    /// Feeds packets from `peripheral` every 0.5 s over [start, end).
    mutating func feed(_ peripheral: UUID, _ snapshot: AdvertisementSnapshot, rssi: Int, from start: Double, to end: Double) -> [Event] {
        var events: [Event] = []
        var time = start
        while time < end {
            events += observe(peripheralID: peripheral, shape: RotationShape.key(of: snapshot), rssi: rssi, at: t0 + time)
            time += 0.5
        }
        return events
    }
}

@Suite struct RotationLinkerTests {
    @Test func shapeIgnoresRotatingBytes() {
        #expect(RotationShape.key(of: iphone(1)) == RotationShape.key(of: iphone(200)))
        let airpods = AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x07, 0x02, 0x01, 0x02]))
        #expect(RotationShape.key(of: iphone(1)) != RotationShape.key(of: airpods))
    }

    @Test func addressChangeIsFollowed() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -60, from: 0, to: 60)
        // The phone switches address: the old ID goes silent, a new one starts 1 s later.
        let events = linker.feed(id(2), iphone(99), rssi: -62, from: 61, to: 70)
        #expect(events.contains(.assigned(peripheralID: id(2), trackID: id(1), linkedFrom: id(1))))
        #expect(linker.trackID(of: id(2)) == id(1))
        // And again: chains stay on the first ID's track.
        _ = linker.feed(id(3), iphone(42), rssi: -61, from: 71, to: 80)
        #expect(linker.trackID(of: id(3)) == id(1))
        #expect(linker.peripheralIDs(inTrack: id(1)) == [id(1), id(2), id(3)])
    }

    @Test func newIDWaitsBeforeBeingDecided() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -60, from: 0, to: 10)
        _ = linker.feed(id(2), iphone(2), rssi: -60, from: 10.5, to: 11)
        #expect(linker.isUndecided(id(2)))
        #expect(linker.trackID(of: id(2)) == nil)
        _ = linker.tick(now: t0 + 14)
        #expect(linker.trackID(of: id(2)) == id(1))
    }

    @Test func twoPhonesSideBySideStayApart() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -60, from: 0, to: 30)
        // A second identical phone arrives while the first keeps talking.
        var events: [RotationLinker.Event] = []
        var time = 30.0
        while time < 40 {
            events += linker.observe(peripheralID: id(1), shape: RotationShape.key(of: iphone(1)), rssi: -60, at: t0 + time)
            events += linker.observe(peripheralID: id(2), shape: RotationShape.key(of: iphone(2)), rssi: -61, at: t0 + time + 0.25)
            time += 0.5
        }
        #expect(linker.trackID(of: id(2)) == id(2))
        #expect(events.contains(.assigned(peripheralID: id(2), trackID: id(2), linkedFrom: nil)))
    }

    @Test func differentShapeOrFarSignalIsNotLinked() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -50, from: 0, to: 10)
        let airpods = AdvertisementSnapshot(manufacturerData: Data([0x4C, 0x00, 0x07, 0x02, 0x01, 0x02]))
        _ = linker.feed(id(2), airpods, rssi: -50, from: 11, to: 16)
        #expect(linker.trackID(of: id(2)) == id(2))
        _ = linker.feed(id(3), iphone(3), rssi: -90, from: 11, to: 16)   // 40 dB weaker: not the same phone
        #expect(linker.trackID(of: id(3)) == id(3))
    }

    @Test func ambiguousCrowdIsNotGuessed() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -70, from: 0, to: 10)
        _ = linker.feed(id(2), iphone(2), rssi: -71, from: 0.25, to: 10.25)
        // Both went quiet; a new one appears that fits either equally well.
        _ = linker.feed(id(3), iphone(3), rssi: -70, from: 11, to: 16)
        #expect(linker.trackID(of: id(3)) == id(3))
    }

    @Test func clearlyBetterCandidateWinsInACrowd() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -55, from: 0, to: 10)
        _ = linker.feed(id(2), iphone(2), rssi: -66, from: 0.25, to: 10.25)
        _ = linker.feed(id(3), iphone(3), rssi: -55, from: 11, to: 16)
        #expect(linker.trackID(of: id(3)) == id(1))
    }

    @Test func oldIDSpeakingAgainUndoesTheLink() {
        var linker = RotationLinker()
        _ = linker.feed(id(1), iphone(1), rssi: -60, from: 0, to: 10)
        _ = linker.feed(id(2), iphone(2), rssi: -60, from: 11, to: 16)
        #expect(linker.trackID(of: id(2)) == id(1))
        let events = linker.feed(id(1), iphone(1), rssi: -60, from: 20, to: 21)
        #expect(events.contains(.split(peripheralIDs: [id(2)], fromTrack: id(1))))
        #expect(linker.trackID(of: id(2)) == id(2))
        #expect(linker.trackID(of: id(1)) == id(1))
    }

    @Test func disabledLinkerKeepsEveryIDSeparate() {
        var settings = RotationLinker.Settings()
        settings.isEnabled = false
        var linker = RotationLinker(settings: settings)
        _ = linker.feed(id(1), iphone(1), rssi: -60, from: 0, to: 10)
        _ = linker.feed(id(2), iphone(2), rssi: -60, from: 11, to: 16)
        #expect(linker.trackID(of: id(2)) == id(2))
    }
}

@Suite struct AppleContinuityTests {
    @Test func parsesMessagesAndNamesKinds() {
        let data = Data([0x4C, 0x00, 0x10, 0x05, 0x1B, 0x18, 0x01, 0x02, 0x44, 0x0C, 0x01, 0x00])
        let messages = AppleContinuity.messages(in: data)
        #expect(messages?.map(\.type) == [0x10, 0x0C])
        #expect(messages?.first?.name == "Nearby Info")
        #expect(AppleContinuity.kind(of: data) == "iPhone, iPad, Mac or Watch")

        let separatedTag = Data([0x4C, 0x00, 0x12, 0x19] + Array(repeating: 0xAB, count: 25))
        #expect(AppleContinuity.kind(of: separatedTag) == "Find My item away from its owner")
        #expect(CategoryGuesser.guess(AdvertisementSnapshot(manufacturerData: separatedTag)) == .tracker)

        #expect(AppleContinuity.messages(in: Data([0x06, 0x00, 0x01, 0x09])) == nil)   // Microsoft, not Apple
        #expect(AppleContinuity.messages(in: Data([0x4C, 0x00, 0x10, 0x09, 0x01])) == nil)   // truncated
    }
}

@Suite struct FinderTests {
    @Test func distanceGrowsAsSignalFades() {
        let near = DistanceEstimator.metres(rssi: -50, txPower: nil)
        let far = DistanceEstimator.metres(rssi: -85, txPower: nil)
        #expect(near < 1 && far > 10)
        #expect(DistanceEstimator.proximity(metres: near) < DistanceEstimator.proximity(metres: far))
        #expect(abs(DistanceEstimator.metres(rssi: -60, txPower: nil) - 1) < 0.01)
        // A device that says it transmits quietly is closer than its signal suggests.
        #expect(DistanceEstimator.metres(rssi: -70, txPower: -20) < DistanceEstimator.metres(rssi: -70, txPower: nil))
        #expect(DistanceEstimator.label(metres: 0.4) == "< 1 m")
        #expect(DistanceEstimator.label(metres: 3.4) == "≈ 3 m")
    }

    @Test func beepsSpeedUpAndRiseWhenCloser() {
        let faint = SignalMeter.strength(rssi: -95), close = SignalMeter.strength(rssi: -40)
        #expect(faint < close)
        #expect(SignalMeter.beepInterval(strength: close) < SignalMeter.beepInterval(strength: faint))
        #expect(SignalMeter.beepPitch(strength: close) > SignalMeter.beepPitch(strength: faint))
        #expect(abs(SignalMeter.beepInterval(strength: 1) - 0.1) < 0.001)
    }

    @Test func meterSeesTheTrend() {
        var meter = SignalMeter()
        for step in 0..<20 { meter.add(rssi: -90 + step * 2, at: t0 + Double(step) * 0.25) }
        #expect(meter.trend(now: t0 + 5) == .warmer)
        #expect(meter.peak != nil)
        for step in 0..<20 { meter.add(rssi: -50 - step * 2, at: t0 + 5 + Double(step) * 0.25) }
        #expect(meter.trend(now: t0 + 10) == .colder)
        #expect(meter.isLost(now: t0 + 20))
    }

    @Test func sweepPointsTowardsTheStrongestDirection() {
        var sweep = DirectionSweep()
        for degrees in stride(from: 0.0, to: 360, by: 5) {
            // Strongest at 90° (east), weakest behind.
            let rssi = -70 + 12 * cos((degrees - 90) * .pi / 180)
            sweep.add(heading: degrees, rssi: rssi)
        }
        let best = try! #require(sweep.bestHeading)
        #expect(abs(best - 90) <= 15)
        #expect(sweep.coverage == 1)

        var partial = DirectionSweep()
        partial.add(heading: 10, rssi: -50)
        #expect(partial.bestHeading == nil)   // not enough of the circle yet
    }
}
