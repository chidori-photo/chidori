// Covers "A change finds the catalog damaged" in features/catalog/catalog-backup.feature.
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
