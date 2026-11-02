import Foundation

/// The little bit of a profile the suggester needs.
public struct MergeCandidate: Sendable, Hashable {
    public var profileID: UUID
    public var fingerprint: Fingerprint
    public var firstSeen: Date
    public var lastSeen: Date
    /// Stable hardware addresses (public / random static), formatted "AA:BB:CC:DD:EE:FF".
    public var stableAddresses: [String]
    /// Profiles the owner said are *not* the same device.
    public var dismissed: Set<UUID>

    public init(profileID: UUID, fingerprint: Fingerprint, firstSeen: Date, lastSeen: Date,
                stableAddresses: [String] = [], dismissed: Set<UUID> = []) {
        self.profileID = profileID
        self.fingerprint = fingerprint
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.stableAddresses = stableAddresses
        self.dismissed = dismissed
    }
}

public struct MergeSuggestion: Sendable, Hashable, Identifiable {
    /// The older profile, which would keep its ID.
    public var keep: UUID
    /// The newer profile, which would be folded into `keep`.
    public var absorb: UUID
    public var score: Double
    public var reason: String
    public var id: String { "\(keep)-\(absorb)" }
}

public enum MergeSuggester {
    /// How much two profiles may overlap in time and still be one device.
    /// One physical device under a new ID means the old ID went quiet, so
    /// two profiles seen side by side for longer than this are two devices
    /// (two bulbs of the same model, for example).
    public static let allowedOverlap: TimeInterval = 120

    /// Suggests merges. Never merges. Compares only profiles that share a name
    /// or a stable address, so it stays fast with thousands of profiles.
    public static func suggestions(for candidates: [MergeCandidate]) -> [MergeSuggestion] {
        var buckets: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            if let name = candidate.fingerprint.name?.lowercased(), !name.isEmpty {
                buckets["n:" + name, default: []].append(index)
            }
            for address in candidate.stableAddresses {
                buckets["a:" + address.uppercased(), default: []].append(index)
            }
        }

        var results: [String: MergeSuggestion] = [:]
        for indices in buckets.values where indices.count > 1 {
            for i in indices.indices {
                for j in indices.indices where j > i {
                    var a = candidates[indices[i]], b = candidates[indices[j]]
                    if a.firstSeen > b.firstSeen { swap(&a, &b) }   // a is older
                    guard a.profileID != b.profileID,
                          !a.dismissed.contains(b.profileID), !b.dismissed.contains(a.profileID)
                    else { continue }

                    let sharedAddress = Set(a.stableAddresses.map { $0.uppercased() })
                        .intersection(b.stableAddresses.map { $0.uppercased() }).first
                    let suggestion: MergeSuggestion
                    if let sharedAddress {
                        // A stable hardware address is strong evidence, even if they overlap in time.
                        suggestion = MergeSuggestion(keep: a.profileID, absorb: b.profileID, score: 1,
                                                     reason: "Same hardware address \(sharedAddress)")
                    } else {
                        guard b.firstSeen >= a.lastSeen.addingTimeInterval(-allowedOverlap) else { continue }
                        let score = FingerprintMatcher.score(a.fingerprint, b.fingerprint)
                        guard score >= FingerprintMatcher.suggestThreshold else { continue }
                        suggestion = MergeSuggestion(
                            keep: a.profileID, absorb: b.profileID, score: score,
                            reason: "Same name and broadcast shape (\(Int((score * 100).rounded()))% match), and the older one stopped appearing when the newer one started")
                    }
                    if let existing = results[suggestion.id], existing.score >= suggestion.score { continue }
                    results[suggestion.id] = suggestion
                }
            }
        }
        return results.values.sorted { ($0.score, $0.id) > ($1.score, $1.id) }
    }
}
