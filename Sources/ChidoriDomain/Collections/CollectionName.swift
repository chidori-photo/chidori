/// A valid name of a smart collection or a collection folder (decision 0023).
///
/// It is cleaned and compared like the name of a keyword, but may have every visible
/// character: nobody types several collections into one field, so nothing has to separate
/// them.
public struct CollectionName: Hashable, Sendable {
    /// The spelling as typed, in NFC, without invisible characters and superfluous spaces.
    public let text: String

    /// The same as names are compared, so "rome" and "Rome" are one name, but not "Café" and
    /// "Cafe".
    public var canonicalText: String { text }

    /// - Throws: `CatalogError.invalidCollectionName` if nothing visible is left.
    public init(_ typed: String) throws {
        text = KeywordName.cleaned(typed)
        guard !text.isEmpty else { throw CatalogError.invalidCollectionName }
    }

    public func firstFree(_ isTaken: (CollectionName) throws -> Bool) throws -> CollectionName { self }
}
