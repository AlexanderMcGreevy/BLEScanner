import Foundation

/// The parts of a profile the owner entered or the app read from the device.
/// These are what must never be lost, so merging and un-merging are defined
/// here as pure functions and unit tested.
public struct ProfileCore: Sendable, Hashable, Codable {
    public var nickname: String?
    public var notes: String
    public var categoryOverride: DeviceCategory?
    public var isStarred: Bool
    public var gattSnapshot: GATTSnapshot?
    public var dismissedMergeIDs: [UUID]
    public var dismissedAddresses: [String]
    /// "My device": the only kind of profile experiment mode can write to.
    public var isPinned: Bool
    /// Commands the device's own app is known to send (entered by hand or from a capture).
    public var knownCommands: [KnownCommand]

    public init(nickname: String? = nil, notes: String = "", categoryOverride: DeviceCategory? = nil,
                isStarred: Bool = false, gattSnapshot: GATTSnapshot? = nil,
                dismissedMergeIDs: [UUID] = [], dismissedAddresses: [String] = [],
                isPinned: Bool = false, knownCommands: [KnownCommand] = []) {
        self.nickname = nickname
        self.notes = notes
        self.categoryOverride = categoryOverride
        self.isStarred = isStarred
        self.gattSnapshot = gattSnapshot
        self.dismissedMergeIDs = dismissedMergeIDs
        self.dismissedAddresses = dismissedAddresses
        self.isPinned = isPinned
        self.knownCommands = knownCommands
    }

    enum CodingKeys: String, CodingKey {
        case nickname, notes, categoryOverride, isStarred, gattSnapshot, dismissedMergeIDs, dismissedAddresses
        case isPinned, knownCommands
    }

    /// Reads exports and merge records made before experiment mode existed (no pin, no known commands).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        categoryOverride = try c.decodeIfPresent(DeviceCategory.self, forKey: .categoryOverride)
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        gattSnapshot = try c.decodeIfPresent(GATTSnapshot.self, forKey: .gattSnapshot)
        dismissedMergeIDs = try c.decodeIfPresent([UUID].self, forKey: .dismissedMergeIDs) ?? []
        dismissedAddresses = try c.decodeIfPresent([String].self, forKey: .dismissedAddresses) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        knownCommands = try c.decodeIfPresent([KnownCommand].self, forKey: .knownCommands) ?? []
    }

    /// The survivor's fields after absorbing another profile. Nothing from
    /// either side is dropped: notes are joined, and the survivor's own
    /// values win where only one can be kept.
    public static func merged(survivor: ProfileCore, absorbed: ProfileCore, absorbedLabel: String) -> ProfileCore {
        var result = survivor
        if result.nickname?.isEmpty ?? true { result.nickname = absorbed.nickname }
        let absorbedNotes = absorbed.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !absorbedNotes.isEmpty {
            result.notes = survivor.notes.isEmpty
                ? absorbed.notes
                : survivor.notes + "\n\n--- merged from \(absorbedLabel) ---\n" + absorbed.notes
        }
        result.categoryOverride = survivor.categoryOverride ?? absorbed.categoryOverride
        result.isStarred = survivor.isStarred || absorbed.isStarred
        result.gattSnapshot = survivor.gattSnapshot ?? absorbed.gattSnapshot
        result.dismissedMergeIDs = Array(Set(survivor.dismissedMergeIDs + absorbed.dismissedMergeIDs)).sorted { $0.uuidString < $1.uuidString }
        result.dismissedAddresses = Array(Set(survivor.dismissedAddresses + absorbed.dismissedAddresses)).sorted()
        // Pinned only if both were: merging a pinned profile with an unpinned one
        // defaults to unpinned, and the owner has to choose to keep the pin.
        result.isPinned = survivor.isPinned && absorbed.isPinned
        result.knownCommands = survivor.knownCommands
            + absorbed.knownCommands.filter { command in !survivor.knownCommands.contains { $0.id == command.id } }
        return result
    }

    /// Undoes a merge on the survivor. Each field goes back to its pre-merge
    /// value *only if* the owner has not changed it since the merge, so edits
    /// made after the merge are not thrown away. (The absorbed profile's own
    /// fields are restored separately, from the merge record.)
    public func undoingMerge(before: ProfileCore, after: ProfileCore) -> ProfileCore {
        var result = self
        if nickname == after.nickname { result.nickname = before.nickname }
        if notes == after.notes { result.notes = before.notes }
        if categoryOverride == after.categoryOverride { result.categoryOverride = before.categoryOverride }
        if isStarred == after.isStarred { result.isStarred = before.isStarred }
        if gattSnapshot == after.gattSnapshot { result.gattSnapshot = before.gattSnapshot }
        if dismissedMergeIDs == after.dismissedMergeIDs { result.dismissedMergeIDs = before.dismissedMergeIDs }
        if dismissedAddresses == after.dismissedAddresses { result.dismissedAddresses = before.dismissedAddresses }
        if isPinned == after.isPinned { result.isPinned = before.isPinned }
        if knownCommands == after.knownCommands { result.knownCommands = before.knownCommands }
        return result
    }

    /// True when the owner entered something here, or the app read the device.
    public var hasOwnerData: Bool {
        !(nickname?.isEmpty ?? true) || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || categoryOverride != nil || gattSnapshot != nil || isPinned || !knownCommands.isEmpty
    }
}
