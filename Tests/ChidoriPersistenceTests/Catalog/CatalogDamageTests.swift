// Covers "A change finds the catalog damaged" in features/catalog/catalog-backup.feature.
import GRDB
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriPersistence

@Test(arguments: OwnChange.allCases)
func aChangeSaysThatTheCatalogIsDamagedAndChangesNothing(change: OwnChange) throws {
    let folder = try CatalogFolder(itemCount: 3)
    let catalog = folder.catalog
    let earlier = try OwnChange.prepare(catalog)
    let photos = try catalog.mediaItems(ids: [1, 2])
    let before = try ownWork(catalog)
    let damage = try folder.damage(change.table)

    #expect(throws: CatalogError.damaged) { try change.make(in: catalog, after: earlier, to: photos) }

    // Only then can the damaged table be compared too.
    try folder.repair(damage)
    #expect(try ownWork(catalog) == before)
    try change.make(in: catalog, after: earlier, to: photos)
    #expect(try ownWork(catalog) != before)
}

/// The new keyword is written before the damage is found.
@Test func damageFoundInTheMiddleOfAChangeTakesAllOfItBack() throws {
    let folder = try CatalogFolder(itemCount: 3)
    let catalog = folder.catalog
    _ = try OwnChange.prepare(catalog)
    let photos = try catalog.mediaItems(ids: [1, 2])
    let before = try ownWork(catalog)
    let damage = try folder.damage("media_item_keywords")

    #expect(throws: CatalogError.damaged) {
        try catalog.addKeywords([.new(KeywordPath(KeywordName("Boats"), []), inside: nil)], moving: [], to: photos)
    }
    try folder.repair(damage)
    #expect(try ownWork(catalog) == before)
}

/// Reads that end when a task is canceled, and those of a shuffle, have a way of their own.
@Test func aReadSaysThatTheCatalogIsDamaged() async throws {
    let folder = try CatalogFolder(itemCount: 3)
    let catalog = folder.catalog
    try folder.damage("folders")

    #expect(throws: CatalogError.damaged) { try catalog.folders() }
    await #expect(throws: CatalogError.damaged) { try await catalog.photoCounts() }
}

/// Taken for damage, one of these would tell the user to put a backup in the place of a catalog
/// that is fine.
@Test(arguments: [
    ResultCode.SQLITE_BUSY, .SQLITE_BUSY_SNAPSHOT, .SQLITE_LOCKED, .SQLITE_READONLY, .SQLITE_IOERR, .SQLITE_IOERR_READ,
    .SQLITE_IOERR_SHORT_READ, .SQLITE_IOERR_FSYNC, .SQLITE_FULL, .SQLITE_NOMEM, .SQLITE_CANTOPEN, .SQLITE_PROTOCOL,
    .SQLITE_SCHEMA, .SQLITE_INTERRUPT, .SQLITE_CONSTRAINT_TRIGGER, .SQLITE_CONSTRAINT_FOREIGNKEY, .SQLITE_PERM,
    .SQLITE_AUTH, .SQLITE_MISMATCH, .SQLITE_ERROR,
])
func whatCanPassIsNotDamage(code: ResultCode) {
    #expect(CatalogDatabase.catalogError(for: DatabaseError(resultCode: code), in: "test") != .damaged)
}

@Test(arguments: [ResultCode.SQLITE_CORRUPT, .SQLITE_CORRUPT_INDEX, .SQLITE_NOTADB])
func onlyTheseMeanDamage(code: ResultCode) {
    #expect(CatalogDatabase.catalogError(for: DatabaseError(resultCode: code), in: "test") == .damaged)
}
