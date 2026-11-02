import Foundation
import Testing
@testable import BLECore

@Suite struct ByteChangeTests {
    /// Stage 5 "done when": with a scripted payload series, only the changing byte positions are flagged.
    @Test func onlyChangingPositionsAreFlagged() {
        var tracker = ByteChangeTracker(capacity: 10)
        // A pretend thermometer: company ID (0-1) and model (2-3) fixed,
        // temperature in bytes 4-5, a counter in byte 6, fixed trailer in 7.
        let series: [[UInt8]] = [
            [0x88, 0xEC, 0x01, 0x02, 0x10, 0x01, 0x00, 0xAA],
            [0x88, 0xEC, 0x01, 0x02, 0x11, 0x01, 0x01, 0xAA],
            [0x88, 0xEC, 0x01, 0x02, 0x11, 0x01, 0x02, 0xAA],   // temperature unchanged here
            [0x88, 0xEC, 0x01, 0x02, 0x12, 0x02, 0x03, 0xAA],
        ]
        for payload in series { tracker.add(Data(payload)) }
        let analysis = tracker.analysis

        #expect(analysis.changingIndices == [4, 5, 6])
        #expect(analysis.lengthVaries == false)
        let byIndex = Dictionary(uniqueKeysWithValues: analysis.positions.map { ($0.index, $0) })
        #expect(byIndex[4]?.changeCount == 2)
        #expect(byIndex[5]?.changeCount == 1)
        #expect(byIndex[6]?.changeCount == 3)
        #expect(byIndex[6]?.changeRate == 1)
        #expect(byIndex[6]?.distinctValues == 4)
        #expect(byIndex[0]?.isChanging == false)
        #expect(byIndex[7]?.latest == 0xAA)
    }

    @Test func repeatedPayloadsAreSkippedAndCapacityHolds() {
        var tracker = ByteChangeTracker(capacity: 3)
        for _ in 0..<50 { tracker.add(Data([1, 2])) }
        #expect(tracker.payloads.count == 1)
        for i in 0..<10 { tracker.add(Data([1, UInt8(i)])) }
        #expect(tracker.payloads.count == 3)
        #expect(tracker.payloads.last == Data([1, 9]))
    }

    @Test func varyingLengthIsHandled() {
        var tracker = ByteChangeTracker()
        tracker.add(Data([1, 2, 3]))
        tracker.add(Data([1, 2]))
        tracker.add(Data([1, 2, 3, 4]))
        let analysis = tracker.analysis
        #expect(analysis.lengthVaries)
        #expect(analysis.positions.count == 4)
        #expect(analysis.changingIndices == [2, 3])
        #expect(analysis.positions[0].isChanging == false)
    }
}

@Suite struct FingerprintTests {
    let govee = Fingerprint(name: "Govee_H5075_9C1A", serviceUUIDs: ["EC88"], companyID: 0xEC88, manufacturerDataLength: 8)

    @Test func identicalFingerprintsScoreOne() {
        #expect(FingerprintMatcher.score(govee, govee) == 1)
    }

    @Test func noNameMeansNoMatch() {
        let a = Fingerprint(companyID: 0x004C, manufacturerDataLength: 10)
        #expect(FingerprintMatcher.score(a, a) == 0)
    }

    @Test func nameAloneIsNotEnough() {
        let a = Fingerprint(name: "Speaker")
        #expect(FingerprintMatcher.score(a, a) == 0)
    }

    @Test func differentNamesNeverMatch() {
        var other = govee
        other.name = "Govee_H5075_1111"
        #expect(FingerprintMatcher.score(govee, other) == 0)
    }

    @Test func updatedKeepsKnownFields() {
        let partial = Fingerprint(companyID: 0xEC88, manufacturerDataLength: 8)
        let merged = govee.updated(with: partial)
        #expect(merged.name == "Govee_H5075_9C1A")
        #expect(merged.serviceUUIDs == ["EC88"])
    }
}

@Suite struct MergeSuggesterTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let fingerprint = Fingerprint(name: "Govee_H5075_9C1A", serviceUUIDs: ["EC88"], companyID: 0xEC88, manufacturerDataLength: 8)

    /// Stage 2 "done when": a fake changed ID produces a merge suggestion.
    @Test func changedIDProducesSuggestion() {
        let old = MergeCandidate(profileID: UUID(), fingerprint: fingerprint, firstSeen: start, lastSeen: start + 3600)
        let new = MergeCandidate(profileID: UUID(), fingerprint: fingerprint, firstSeen: start + 4000, lastSeen: start + 5000)
        let suggestions = MergeSuggester.suggestions(for: [new, old])
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.keep == old.profileID)
        #expect(suggestions.first?.absorb == new.profileID)
    }

    @Test func twoDevicesSeenTogetherAreNotSuggested() {
        let a = MergeCandidate(profileID: UUID(), fingerprint: fingerprint, firstSeen: start, lastSeen: start + 3600)
        let b = MergeCandidate(profileID: UUID(), fingerprint: fingerprint, firstSeen: start + 60, lastSeen: start + 3600)
        #expect(MergeSuggester.suggestions(for: [a, b]).isEmpty)
    }

    @Test func dismissedPairsStayDismissed() {
        let oldID = UUID()
        let old = MergeCandidate(profileID: oldID, fingerprint: fingerprint, firstSeen: start, lastSeen: start + 10)
        let new = MergeCandidate(profileID: UUID(), fingerprint: fingerprint, firstSeen: start + 4000, lastSeen: start + 5000,
                                 dismissed: [oldID])
        #expect(MergeSuggester.suggestions(for: [old, new]).isEmpty)
    }

    @Test func sharedStableAddressSuggestsEvenWithoutName() {
        let a = MergeCandidate(profileID: UUID(), fingerprint: Fingerprint(), firstSeen: start, lastSeen: start + 10,
                               stableAddresses: ["AA:BB:CC:DD:EE:FF"])
        let b = MergeCandidate(profileID: UUID(), fingerprint: Fingerprint(), firstSeen: start + 5, lastSeen: start + 50,
                               stableAddresses: ["aa:bb:cc:dd:ee:ff"])
        let suggestions = MergeSuggester.suggestions(for: [a, b])
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.score == 1)
    }
}

@Suite struct CategoryTests {
    @Test func guesses() {
        #expect(CategoryGuesser.guess(Fingerprint(serviceUUIDs: ["181A"])) == .sensor)
        #expect(CategoryGuesser.guess(Fingerprint(name: "JBL Flip 5")) == .audio)
        #expect(CategoryGuesser.guess(Fingerprint(name: "ihoment_H6159")) == .lighting)
        #expect(CategoryGuesser.guess(Fingerprint(companyID: 0x004C)) == .phoneOrWearable)
        #expect(CategoryGuesser.guess(Fingerprint(serviceDataKeys: ["FEED"])) == .tracker)
        #expect(CategoryGuesser.guess(Fingerprint(companyID: 0x009E)) == .audio)   // Bose, by company name
        #expect(CategoryGuesser.guess(Fingerprint()) == .unknown)
    }
}

@Suite struct ThrottleTests {
    /// Stage 2 "done when": the throttle stores the expected number of rows for a scripted burst.
    @Test func burstIsThrottled() {
        let policy = ThrottlePolicy()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var last: ThrottlePolicy.LastStored?
        var stored = 0
        // 10 minutes of packets, 10 per second, same payload.
        for i in 0..<6000 {
            let now = start + Double(i) / 10
            if policy.shouldStore(previous: last, payloadHash: "same", now: now, isStarred: false, isOpenOnScreen: false) {
                stored += 1
                last = .init(timestamp: now, payloadHash: "same")
            }
        }
        // First packet, then one every 120 s: t = 0, 120, 240, 360, 480.
        #expect(stored == 5)
    }

    @Test func changingPayloadRespectsFloor() {
        let policy = ThrottlePolicy()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var last: ThrottlePolicy.LastStored?
        var stored = 0
        // 60 seconds, payload changes on every packet (10/s).
        for i in 0..<600 {
            let now = start + Double(i) / 10, hash = "p\(i)"
            if policy.shouldStore(previous: last, payloadHash: hash, now: now, isStarred: false, isOpenOnScreen: false) {
                stored += 1
                last = .init(timestamp: now, payloadHash: hash)
            }
        }
        #expect(stored == 2)   // t = 0 and t = 30 (30 s change floor)

        last = nil; stored = 0
        for i in 0..<600 {
            let now = start + Double(i) / 10, hash = "p\(i)"
            if policy.shouldStore(previous: last, payloadHash: hash, now: now, isStarred: true, isOpenOnScreen: false) {
                stored += 1
                last = .init(timestamp: now, payloadHash: hash)
            }
        }
        #expect(stored == 30)  // every 2 s for starred devices
    }

    @Test func retentionRules() {
        let policy = RetentionPolicy()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now - 2 * 24 * 3600
        #expect(policy.shouldPrune(.init(isStarred: false, sightingCount: 2, lastSeen: old, hasOwnerData: false), now: now))
        #expect(!policy.shouldPrune(.init(isStarred: true, sightingCount: 2, lastSeen: old, hasOwnerData: false), now: now))
        #expect(!policy.shouldPrune(.init(isStarred: false, sightingCount: 2, lastSeen: old, hasOwnerData: true), now: now))
        #expect(!policy.shouldPrune(.init(isStarred: false, sightingCount: 50, lastSeen: old, hasOwnerData: false), now: now))
        #expect(!policy.shouldPrune(.init(isStarred: false, sightingCount: 2, lastSeen: now - 60, hasOwnerData: false), now: now))
        #expect(policy.sightingCutoff(now: now) == now - 7 * 24 * 3600)
    }
}

@Suite struct ProfileCoreTests {
    /// The core of the Stage 2 merge/undo rule: merging two profiles with
    /// notes and then undoing it loses nothing. (The app-level test also
    /// covers addresses, sightings and peripheral IDs.)
    @Test func mergeAndUndoLoseNothing() {
        let survivor = ProfileCore(nickname: "Kitchen sensor", notes: "Bytes 4-5 are temperature", isStarred: true)
        let absorbed = ProfileCore(nickname: "Other name", notes: "Seen after BT reset", categoryOverride: .sensor)
        let merged = ProfileCore.merged(survivor: survivor, absorbed: absorbed, absorbedLabel: "profile B")

        #expect(merged.nickname == "Kitchen sensor")
        #expect(merged.notes.contains("Bytes 4-5 are temperature"))
        #expect(merged.notes.contains("Seen after BT reset"))
        #expect(merged.categoryOverride == .sensor)
        #expect(merged.isStarred)

        let undone = merged.undoingMerge(before: survivor, after: merged)
        #expect(undone == survivor)
    }

    @Test func undoKeepsEditsMadeAfterMerge() {
        let survivor = ProfileCore(notes: "A")
        let absorbed = ProfileCore(notes: "B")
        let merged = ProfileCore.merged(survivor: survivor, absorbed: absorbed, absorbedLabel: "B")
        var edited = merged
        edited.notes = "Rewritten by owner"
        edited.nickname = "New nickname"
        let undone = edited.undoingMerge(before: survivor, after: merged)
        #expect(undone.notes == "Rewritten by owner")
        #expect(undone.nickname == "New nickname")
    }
}
