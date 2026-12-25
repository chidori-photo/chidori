/// A saved rule tree with a name. Which items are in it is worked out when it is
/// opened, and never stored (domain invariant D15, decision 0023).
public struct SmartCollection: Hashable, Sendable {
    public let id: Int64
    /// The collection folder it is in, or nil at the top level.
    public let folderID: Int64?
    public let name: CollectionName
    public let rules: RuleTree

    public init(id: Int64, folderID: Int64? = nil, name: CollectionName, rules: RuleTree) {
        self.id = id
        self.folderID = folderID
        self.name = name
        self.rules = rules
    }

    public var reference: CollectionReference { CollectionReference(id: id, folderID: folderID, name: name) }
}

/// A collection in a list or an error, where its rules don't matter. Two collections in
/// different folders can have the same name, so the ID tells which one is meant.
public struct CollectionReference: Hashable, Sendable {
    public let id: Int64
    /// The collection folder it is in, or nil at the top level.
    public let folderID: Int64?
    /// Nil if the stored name can't be read. The collection can still get a new one.
    public let name: CollectionName?

    public init(id: Int64, folderID: Int64? = nil, name: CollectionName?) {
        self.id = id
        self.folderID = folderID
        self.name = name
    }
}
