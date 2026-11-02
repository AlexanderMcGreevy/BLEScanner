import Foundation

/// What a device "looks like" in its broadcasts, used to guess that two iOS
/// peripheral IDs might be the same physical device.
///
/// iOS hides real hardware addresses and gives each device a UUID that can
/// change (after a Bluetooth reset, or because the device rotates its address).
/// A fingerprint lets the app *suggest* a merge. It never merges on its own.
public struct Fingerprint: Sendable, Hashable, Codable {
    public var name: String?
    public var serviceUUIDs: [String]
    public var companyID: UInt16?
    public var manufacturerDataLength: Int?
    public var serviceDataKeys: [String]

    public init(name: String? = nil, serviceUUIDs: [String] = [], companyID: UInt16? = nil,
                manufacturerDataLength: Int? = nil, serviceDataKeys: [String] = []) {
        self.name = name
        self.serviceUUIDs = serviceUUIDs.sorted()
        self.companyID = companyID
        self.manufacturerDataLength = manufacturerDataLength
        self.serviceDataKeys = serviceDataKeys.sorted()
    }

    public init(snapshot: AdvertisementSnapshot, peripheralName: String? = nil) {
        self.init(
            name: snapshot.localName ?? peripheralName,
            serviceUUIDs: snapshot.serviceUUIDs + snapshot.overflowServiceUUIDs,
            companyID: snapshot.companyID,
            manufacturerDataLength: snapshot.manufacturerData?.count,
            serviceDataKeys: Array(snapshot.serviceData.keys)
        )
    }

    /// Combines an older fingerprint with a newer one. Fields the newer one has
    /// win; fields it lacks are kept (a scan response with the name may arrive
    /// only now and then, so a missing name is not a changed name).
    public func updated(with newer: Fingerprint) -> Fingerprint {
        Fingerprint(
            name: newer.name ?? name,
            serviceUUIDs: newer.serviceUUIDs.isEmpty ? serviceUUIDs : newer.serviceUUIDs,
            companyID: newer.companyID ?? companyID,
            manufacturerDataLength: newer.manufacturerDataLength ?? manufacturerDataLength,
            serviceDataKeys: newer.serviceDataKeys.isEmpty ? serviceDataKeys : newer.serviceDataKeys
        )
    }
}

public enum FingerprintMatcher {
    /// Weights for each part of the fingerprint. Only parts *both* sides have
    /// count, and the score is earned / possible, so a device without
    /// manufacturer data is not punished for it.
    static let nameWeight = 0.4
    static let companyWeight = 0.2
    static let servicesWeight = 0.2
    static let lengthWeight = 0.1
    static let serviceDataWeight = 0.1

    /// Score needed to suggest a merge.
    public static let suggestThreshold = 0.85
    /// Minimum evidence needed: the name plus at least one more matching kind of field.
    static let minimumPossible = 0.6

    /// 0 (different) ... 1 (identical). Requires both sides to have the same
    /// name, because without a name lots of unrelated devices look alike
    /// (every iPhone advertises Apple's company ID with similar lengths).
    public static func score(_ a: Fingerprint, _ b: Fingerprint) -> Double {
        guard let nameA = a.name?.lowercased(), let nameB = b.name?.lowercased(),
              !nameA.isEmpty, nameA == nameB else { return 0 }
        var earned = nameWeight, possible = nameWeight
        if let ca = a.companyID, let cb = b.companyID {
            possible += companyWeight
            if ca == cb { earned += companyWeight }
        }
        if !a.serviceUUIDs.isEmpty, !b.serviceUUIDs.isEmpty {
            let sa = Set(a.serviceUUIDs), sb = Set(b.serviceUUIDs)
            possible += servicesWeight
            earned += servicesWeight * Double(sa.intersection(sb).count) / Double(sa.union(sb).count)
        }
        if let la = a.manufacturerDataLength, let lb = b.manufacturerDataLength {
            possible += lengthWeight
            if la == lb { earned += lengthWeight }
        }
        if !a.serviceDataKeys.isEmpty, !b.serviceDataKeys.isEmpty {
            possible += serviceDataWeight
            if a.serviceDataKeys == b.serviceDataKeys { earned += serviceDataWeight }
        }
        guard possible >= minimumPossible - 0.0001 else { return 0 }
        return earned / possible
    }
}
