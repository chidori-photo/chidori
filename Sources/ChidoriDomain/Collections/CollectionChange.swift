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
    /// The name as it is compared, or nil if it takes none. Bytes too.
    public let storedComparedName: Data?
    /// Nil for a collection folder, which has no rules.
    public let storedRules: Data?
    /// The smart collections that its rules name.
    public let usedIDs: Set<Int64>

    public init(
        _ entry: CollectionEntry, storedName: Data, storedComparedName: Data?, storedRules: Data? = nil,
        usedIDs: Set<Int64> = []
    ) {
        self.entry = entry
        self.storedName = storedName
        self.storedComparedName = storedComparedName
        self.storedRules = storedRules
        self.usedIDs = usedIDs
    }

    /// As `CollectionTree` compares it.
    var comparedName: String? { storedComparedName.map { String(decoding: $0, as: UTF8.self) } }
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

    /// All that is there now because of it, or was before it was deleted, in the order in which it can
    /// be put back.
    public var records: [CollectionRecord] {
        switch self {
        case .added(let record, let inside), .deleted(let record, let inside): [record] + inside
        case .changed(_, let record): [record]
        }
    }

    /// Whether nothing was changed, such as by an undo that no longer fit.
    public var isEmpty: Bool { if case .changed(let before, let after) = self { before == after } else { false } }

    /// What undoing it does.
    public var inverse: CollectionChange {
        switch self {
        case .added(let record, let inside): .deleted(record, inside: inside)
        case .changed(let before, let after): .changed(from: after, to: before)
        case .deleted(let record, let inside): .added(record, inside: inside)
        }
    }
}
