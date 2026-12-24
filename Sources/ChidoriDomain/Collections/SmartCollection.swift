/// A saved rule tree with a name. Which items are in it is worked out when it is
/// opened, and never stored (domain invariant D15, decision 0023).
public struct SmartCollection: Hashable, Sendable {
    public let id: Int64
    public let name: CollectionName
    public let rules: RuleTree

    public init(id: Int64, name: CollectionName, rules: RuleTree) {
        self.id = id
        self.name = name
        self.rules = rules
    }

    public var reference: CollectionReference { CollectionReference(id: id, name: name) }
}

/// A collection in a list or an error, where its rules don't matter. Two collections
/// can have the same name, so the ID tells which one is meant.
public struct CollectionReference: Hashable, Sendable {
    public let id: Int64
    /// Nil if the stored name can't be read. The collection can still get a new one.
    public let name: CollectionName?

    public init(id: Int64, name: CollectionName?) {
        self.id = id
        self.name = name
    }
}
