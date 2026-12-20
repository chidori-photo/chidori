// Stub entry point for the local catalog database; implementation follows
// the failing tests.

import GRDB

public final class CatalogDatabase {
    private let dbQueue: DatabaseQueue

    /// Opens the catalog without applying any schema yet.
    public init(path: String) throws {
        dbQueue = try DatabaseQueue(path: path)
    }

    internal func write<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.write(body)
    }

    internal func read<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.read(body)
    }
}
