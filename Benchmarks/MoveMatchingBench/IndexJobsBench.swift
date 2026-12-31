import Foundation
import GRDB
import LibraryShape
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of how long a label waits while an index job starts, pauses, goes on or ends (#903), with
// 48,000 made-up folders. The catalog has one writer, so a label waits for whatever writes before it.
//
// Someone sets the label of a photo again and again meanwhile. The longest of these times is what counts.
// The goal is less than 100 ms.

private struct WrongResult: Error {
    let reason: String
}

private func milliseconds(_ duration: Duration) -> Double { duration / .milliseconds(1) }

private func text(_ value: Double) -> String { String(format: "%.1f", value) }

/// Writes the rows with SQL, and the production code makes the schema. Every folder has ten photos, and
/// none was ever checked.
private func fill(_ path: String, with folders: [LibraryFolders.Folder]) throws {
    let catalog = try CatalogDatabase(path: path)
    guard let identity = VolumeIdentity(networkServer: "server", share: "share") else {
        throw WrongResult(reason: "The volume has no identity.")
    }
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: folders[0].path))
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        for folder in folders.dropFirst() {
            try db.execute(
                sql: """
                    INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (?, ?, ?, ?, ?, ?, 'notIndexed')
                    """,
                arguments: [
                    folder.id, root.volumeID, folder.parentID, folder.name, folder.path.displayPath,
                    folder.path.canonicalKey,
                ])
        }
        try db.execute(sql: """
            WITH RECURSIVE numbers(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM numbers WHERE n < 9)
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
            SELECT id, 'photo', 'img_' || n || '.jpg', 'img_' || n || '.jpg', 1000000 + id, 1, 1
            FROM folders CROSS JOIN numbers
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

/// Changes the label of a photo again and again on a thread of its own, like a user who never stops, and
/// notes how long each change took.
private final class Labeler: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []
    private var isDone = false
    private let ended = DispatchSemaphore(value: 0)

    init(_ catalog: CatalogDatabase, _ photo: MediaItem) {
        Thread.detachNewThread { [self] in
            var label = Label.red
            while !lock.withLock({ isDone }) {
                let time = ContinuousClock().measure { _ = try? catalog.setMediaItemColorLabels([photo], label: label) }
                lock.withLock { times.append(milliseconds(time)) }
                label = label == .red ? .blue : .red
                usleep(500)
            }
            ended.signal()
        }
        usleep(20_000)
        lock.withLock { times = [] }
    }

    /// The longest time that a change took.
    func stop() -> Double {
        usleep(5_000)
        lock.withLock { isDone = true }
        ended.wait()
        return times.max() ?? .infinity
    }
}

func measureIndexJobs(in directory: URL) async throws {
    guard let shape = LibraryShape(changing: "folders=48000") else { throw WrongResult(reason: "There is no usual shape.") }
    let folders = try LibraryFolders(shape).folders
    let path = directory.appendingPathComponent("jobs.sqlite").path
    try fill(path, with: folders)
    let catalog = try CatalogDatabase(path: path)
    guard let photo = try catalog.mediaItems(inFolder: 1).first else { throw WrongResult(reason: "There is no photo.") }
    print("\n\(shape)\n")

    var names: [String] = []
    var results: [String: (took: [Double], waited: [Double])] = [:]
    func measure(_ name: String, _ body: () throws -> Bool) throws {
        let labeler = Labeler(catalog, photo)
        var isRight = false
        let time = try ContinuousClock().measure { isRight = try body() }
        let waited = labeler.stop()
        guard isRight else { throw WrongResult(reason: "\(name) did nothing.") }
        if results[name] == nil { names.append(name) }
        results[name, default: ([], [])].took.append(milliseconds(time))
        results[name, default: ([], [])].waited.append(waited)
    }
    /// Stands for the NAS.
    func change(_ sql: String) throws {
        let queue = try DatabaseQueue(path: path)
        try queue.write { try $0.execute(sql: sql) }
        try queue.close()
    }

    for _ in 0..<5 {
        try change("UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL, is_chosen = 0")
        let scope = IndexScope.everything
        let plan = try scope.plan(rootID: 1, folders: catalog.folders())
        try measure("Queue a job for all folders") { try catalog.applyIndexScopePlan(plan, scope: scope).id > 0 }
        try measure("Start it") { try catalog.startNextIndexJob() != nil }
        try measure("Pause it") { try catalog.interruptActiveIndexJob() != nil }
        try measure("Go on with it") { try catalog.startNextIndexJob() != nil }
        try change("UPDATE folders SET index_state = 'indexed', last_checked_at = 1")
        try measure("End it") { try catalog.completeActiveIndexJob() != nil }

        try change("UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL")
        let again = try scope.plan(rootID: 1, folders: catalog.folders())
        _ = try catalog.applyIndexScopePlan(again, scope: scope)
        try measure("Give up on it") { try catalog.abandonActiveIndexJob() != nil }

        try change("UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL, is_chosen = 1")
        try measure("Queue an automatic job for all folders") { try catalog.queueAutomaticIndexJob() != nil }
        try measure("Make way for the user's own job") { try catalog.discardAutomaticIndexJob() }

        try change("""
            UPDATE folders SET index_state = 'indexed', last_checked_at = 1;
            UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL WHERE id > \(folders.count - 10)
            """)
        try measure("Queue an automatic job for ten folders") { try catalog.queueAutomaticIndexJob() != nil }
        try measure("Start that") { try catalog.startNextIndexJob() != nil }
        try measure("Pause that") { try catalog.interruptActiveIndexJob() != nil }
        try measure("Go on with that") { try catalog.startNextIndexJob() != nil }
        try change("UPDATE folders SET index_state = 'indexed', last_checked_at = 1")
        try measure("End that") { try catalog.completeActiveIndexJob() != nil }

        try change("UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL, is_chosen = 0")
        try measure("Choose one folder and queue a job for it") {
            try catalog.registerSubtreeFoldersAndQueueScope(
                volumeID: photo.volumeID, rootID: 1, newFolders: [], selectedPaths: [folders[folders.count - 1].path]
            ).job.id > 0
        }
        _ = try catalog.abandonActiveIndexJob()
    }
    print("| Median and longest of 5 | Takes | Longest | A label waits | Longest |\n|---|---:|---:|---:|---:|")
    for name in names {
        guard let (took, waited) = results[name] else { continue }
        print("| \(name) | \(text(took.sorted()[2])) ms | \(text(took.max() ?? 0)) ms |",
              "\(text(waited.sorted()[2])) ms | \(text(waited.max() ?? 0)) ms |")
    }
}
