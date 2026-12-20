// Stub entry point for relative paths; implementation follows the failing tests.

import Foundation

public enum PathError: Error, Equatable, Sendable {
    case empty
    case absolute
    case containsNUL
    case currentOrParentComponent(String)
}

public struct RelativePath: Hashable, Sendable {
    public let displayPath: String
    public let canonicalKey: String

    /// Rejects everything until the implementation lands.
    public init(_ raw: String) throws {
        throw PathError.empty
    }
}
