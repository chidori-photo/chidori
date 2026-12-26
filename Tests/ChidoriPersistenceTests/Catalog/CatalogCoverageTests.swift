// Covers "The numbers belong together while indexing goes on" in
// features/indexing/index-coverage.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Each query of the coverage in turn has the catalog change right before it, and the
/// change concerns every part of the answer.
@Test func coverageIsFromOneMomentWhateverIsWrittenMeanwhile() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-coverage-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    var queries = 0
    var isChangedMeanwhile = true
    while isChangedMeanwhile {
        try #require(queries < 50)
        let catalog = try CatalogDatabase(path: directory.appendingPathComponent("\(queries).sqlite").path)
        try catalog.write { db in
            try db.execute(sql: """
                INSERT INTO volumes (id, identity_key, kind) VALUES (1, 'nas.local/photos', 'network');
                INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state, is_chosen)
                VALUES (1, 1, NULL, 'Library', 'Library', 'library', 'indexing', 1),
                       (2, 1, 1, 'A', 'Library/A', 'library/a', 'indexing', 1),
                       (3, 1, 1, 'B', 'Library/B', 'library/b', 'stale', 1),
                       (4, 1, 1, 'C', 'Library/C', 'library/c', 'notIndexed', 0);
                INSERT INTO index_jobs (id, scope_kind, status) VALUES (1, 'everything', 'running');
                """)
        }
        let coverage = GetIndexCoverage(store: catalog)
        let before = try coverage.execute()

        // SQLite calls this when a query starts. The reads that follow use the same
        // connection, because each one ends before the next begins.
        let queriesLeft = Mutex(queries)
        try catalog.read { db in
            db.trace { event in
                guard "\(event)".contains("SELECT"), queriesLeft.withLock({ $0 -= 1; return $0 == -1 }) else {
                    return
                }
                do {
                    try catalog.write { db in
                        try db.execute(sql: """
                            UPDATE folders SET index_state = 'indexed', last_checked_at = 5 WHERE id = 1;
                            UPDATE folders SET index_state = 'stale', failure = 'unreadable' WHERE id = 2;
                            UPDATE folders SET is_missing = 1 WHERE id = 3;
                            UPDATE folders SET other_name = 'c' WHERE id = 4;
                            UPDATE index_jobs SET status = 'completed' WHERE id = 1;
                            """)
                    }
                } catch {
                    Issue.record(error)
                }
            }
        }
        let meanwhile = try coverage.execute()
        isChangedMeanwhile = queriesLeft.withLock { $0 < 0 }
        let after = try coverage.execute()

        #expect(meanwhile == before || meanwhile == after, "changed before query \(queries + 1)")
        if isChangedMeanwhile {
            // The change reaches every part, so none of them could go unnoticed.
            #expect(before.hasActiveJob != after.hasActiveJob)
            #expect(before.failedFolders.count != after.failedFolders.count)
            #expect(before.nameConflicts.count != after.nameConflicts.count)
            #expect(before.hasMissingFolders != after.hasMissingFolders)
            #expect(before.chosenFolderCount != after.chosenFolderCount)
            #expect(before.indexingFolderCount != after.indexingFolderCount)
            queries += 1
        }
    }
    #expect(queries >= 7)
}
