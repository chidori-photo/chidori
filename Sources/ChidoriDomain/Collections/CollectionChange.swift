import Foundation

/// A smart collection or a collection folder exactly as the catalog has it, so that undo can put
/// it back (decision 0023, section 5).
///
/// It has the stored texts and not only what chidori makes of them. So one whose name or rules
/// this version can't read comes back as it was, too.
public struct CollectionRecord: Hashable, Sendable {
    public let entry: CollectionEntry
    /// Bytes, because they needn't be valid UTF-8.
    public let storedName: Data
    /// The name as it is compared (`CollectionTree`), or nil if it takes none.
    public let comparedName: String?
    /// Nil for a collection folder, which has no rules.
    public let storedRules: Data?
    /// The smart collections that its rules name.
    public let usedIDs: Set<Int64>

    public init(
        _ entry: CollectionEntry, storedName: Data, comparedName: String?, storedRules: Data? = nil,
        usedIDs: Set<Int64> = []
    ) {
        self.entry = entry
        self.storedName = storedName
        self.comparedName = comparedName
        self.storedRules = storedRules
        self.usedIDs = usedIDs
    }
}

/// What one change to smart collections and their folders really did.
public enum CollectionChange: Equatable, Sendable {
    /// Something that wasn't there before. With a collection folder can come what is `inside` it:
    /// each folder after the one that it is in, then each smart collection after those that it uses.
    case added(CollectionRecord, inside: [CollectionRecord] = [])
    /// Another name, another place or other rules.
    case changed(from: CollectionRecord, to: CollectionRecord)
    /// `inside` is as for `added`.
    case deleted(CollectionRecord, inside: [CollectionRecord] = [])

    /// What the user changed, as it is now, or as it was when it was deleted.
    public var record: CollectionRecord {
        switch self {
        case .added(let record, _), .changed(_, let record), .deleted(let record, _): record
        }
    }

    public var entry: CollectionEntry { record.entry }
    public var id: Int64 { entry.id }
}
