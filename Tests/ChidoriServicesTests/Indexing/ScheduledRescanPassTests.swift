// Covers scheduled rescan passes in features/app/scheduled-rescans.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private final class RescanPassHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private let fingerprint: ContentFingerprint
    private var paths: [String] = []

    init(fingerprint: ContentFingerprint) {
        self.fingerprint = fingerprint
    }

    var calledPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    func quickFingerprint(atPath path: String) throws -> ContentFingerprint {
        lock.lock()
        paths.append(path)
        lock.unlock()
        return fingerprint
    }
}

private func lastRescanAt(_ catalog: RescanCatalog) throws -> Int64? {
    try catalog.database.read { db in
        try Int64.fetchOne(
            db,
            sql: "SELECT last_rescan_at FROM volumes WHERE id = ?",
            arguments: [catalog.root.volumeID]
        )
    }
}

@Test(.timeLimit(.minutes(2)))
func scheduledRescanHashesAtMostOnePassAndSavesWhenItRan() async throws {
    let catalog = try makeRescanCatalog()
    let fileCount = 50_001
    var entries: [FileEntry] = []
    entries.reserveCapacity(fileCount)
    var drafts: [MediaItemDraft] = []
    drafts.reserveCapacity(fileCount)
    for index in 0..<fileCount {
        let name = String(format: "photo%05d.jpg", index)
        entries.append(regularEntry(name))
        drafts.append(try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/\(name)",
            randomKey: Int64(index + 1)
        ))
    }
    try catalog.database.upsertMediaItems(drafts)

    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), entries)
    let hasher = RescanPassHasher(fingerprint: try fingerprint("a"))
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher,
        batchSize: fileCount
    )

    _ = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)

    #expect(hasher.calledPaths.count == 50_000)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.filter { $0.contentFingerprint != nil }.count == 50_000)
    #expect(try lastRescanAt(catalog) == 5_000)
}

@Test(.timeLimit(.minutes(1)))
func stoppedScheduledRescanSavesNoTime() async throws {
    let catalog = try makeRescanCatalog()
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/a.jpg", randomKey: 1),
    ])
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [regularEntry("a.jpg")])
    let hasher = StalledReads()
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let rescan = Task {
        try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    }
    try await hasher.waitForBlocked(1)
    rescan.cancel()
    hasher.open()
    _ = try? await rescan.value

    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)
    #expect(try lastRescanAt(catalog) == nil)
}
