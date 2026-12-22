// Covers features/catalog/catalog-schema.feature.
import GRDB
import Testing
@testable import ChidoriPersistence

/// `just release` reads the same number from the identifiers in a catalog, to
/// name its backup, so the identifiers have to be numbered like this.
@Test func theCatalogNumberIsTheNumberOfTheNewestMigration() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    // Rows are in the order the migrations ran.
    let identifiers = try catalog.read { db in
        try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
    }

    for (index, identifier) in identifiers.enumerated() {
        #expect(identifier.hasPrefix("v\(index + 1)_"))
    }
    #expect(CatalogDatabase.catalogNumber == identifiers.count)
}
