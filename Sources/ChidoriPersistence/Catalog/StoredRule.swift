import ChidoriDomain

/// How the rules of a smart collection are stored.
enum StoredRule {
    static func text(of rules: RuleTree) throws -> String { throw CatalogError.storageFailure }
    static func rules(in text: String) throws -> RuleTree { throw CatalogError.storageFailure }
}
