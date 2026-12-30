import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// The check for damage right after a launch, measured with the same made-up catalog: how long
// does it take, and does it hold up the first folders?

/// Whether this run measures only that (`just bench-catalog-check`).
let measuresCatalogCheck = ProcessInfo.processInfo.environment["CHIDORI_CATALOG_CHECK"] != nil

extension Bench {
    func catalogCheck() async throws {
        let catalog = try CatalogDatabase(path: path)
        row(["Task", "Median in ms", "Longest in ms"])
        row(["---", "---:", "---:"])
        var cached: [Double] = []
        for _ in 0..<5 { cached.append(try await check(catalog)) }
        show("Checking the catalog", cached)
        var uncached: [Double] = []
        for _ in 0..<5 {
            uncached.append(try await withClone { try await check($0) })
        }
        show("Checking the catalog, nothing cached", uncached)
        var thorough: [Double] = []
        for _ in 0..<3 {
            thorough.append(try await withClone { try await check($0, thoroughly: true) })
        }
        show("Checking the catalog thoroughly, nothing cached", thorough)
        var copies: [Double] = []
        for _ in 0..<3 {
            copies.append(try await withClone { clone in
                let copy = path + "-copy"
                defer { unlink(copy) }
                return milliseconds(try clock.measure { _ = try clone.copyCatalog(toFileAtPath: copy) })
            })
        }
        show("Copying it for a backup and checking the copy thoroughly, nothing cached", copies)

        for isChecking in [false, true] {
            let ending = isChecking ? ", during the check" : ""
            var first: [Double] = []
            var again: [Double] = []
            var opened: [Double] = []
            var labeled: [Double] = []
            // Each round is a launch after a restart of the Mac.
            for round in 0..<5 {
                try await withClone { clone in
                    let checking = Task { isChecking ? try await check(clone) : 0 }
                    // Lets the check begin.
                    try await Task.sleep(for: .milliseconds(50))
                    let open = GetFolderContentsPage(store: clone)
                    first.append(milliseconds(try clock.measure { _ = try clone.folders() }))
                    // Now macOS has them in memory, as for each later check or index job.
                    again.append(milliseconds(try clock.measure { _ = try clone.folders() }))
                    // Folders in all parts of the tree, others in each round.
                    for id in stride(from: Int64(round + 1), to: Int64(SyntheticCatalog.folderCount), by: 499) {
                        opened.append(milliseconds(try clock.measure { _ = try open.execute(folderID: id) }))
                        labeled.append(milliseconds(try clock.measure {
                            _ = try clone.setFolderColorLabel(folderID: id, label: .red)
                        }))
                    }
                    _ = try await checking.value
                }
            }
            show("Reading all folders" + ending, first)
            show("Reading all folders again" + ending, again)
            show("Opening a folder" + ending, opened)
            show("Changing the label of a folder" + ending, labeled)
        }
    }

    /// A clone is a new file for macOS, so nothing of it is cached yet.
    private func withClone<Value>(_ body: (CatalogDatabase) async throws -> Value) async throws -> Value {
        let clone = path + "-uncached"
        try FileManager.default.copyItem(atPath: path, toPath: clone)
        defer { for end in ["", "-wal", "-shm"] { unlink(clone + end) } }
        return try await body(try CatalogDatabase(path: clone))
    }

    /// Runs with the low priority that it has in the app.
    private func check(_ catalog: CatalogDatabase, thoroughly: Bool = false) async throws -> Double {
        let reader = NASReader(maxReads: 1, maxThreads: 1, qualityOfService: .utility, timeLimit: .seconds(600))
        return milliseconds(try await clock.measure { try await reader.read { try catalog.checkCatalog(thoroughly: thoroughly) } })
    }

    private func show(_ name: String, _ times: [Double]) {
        row([name, String(format: "%.1f", median(times)), String(format: "%.1f", times.max() ?? 0)])
    }
}
