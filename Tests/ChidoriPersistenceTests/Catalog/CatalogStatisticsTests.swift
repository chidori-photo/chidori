import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Counting folders reads the covering index of the shuffles, without reading media item rows
/// or sorting them.
@Test func statisticsCountDirectFolderPhotosFromTheShuffleIndex() throws {
    let database = try makeDatabase()
    let plan = try database.read { try queryPlan($0, CatalogDatabase.folderPhotoCountsSQL) }
    #expect(plan == ["SCAN media_items USING COVERING INDEX idx_media_items_shuffle"])
}

/// Closing the statistics window cancels its read before it ends.
@Test func aCanceledStatisticsReadStops() async throws {
    let database = try makeDatabase()
    try await database.dbQueue.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        db.trace { event in
            guard "\(event)".contains("media_items") else { return }
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    let read = Task { try await database.statistics() }
    await #expect(throws: CancellationError.self) { _ = try await read.value }
}
