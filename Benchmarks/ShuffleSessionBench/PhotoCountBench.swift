import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// The numbers in the folder tree, measured with the same made-up catalog: how long does it take
// to count the photos and videos of all folders, and does that hold up anything else?

/// Whether this run measures only that (`just bench-photo-counts`).
let measuresPhotoCounts = ProcessInfo.processInfo.environment["CHIDORI_PHOTO_COUNTS"] != nil

extension Bench {
    func photoCounts() async throws {
        let catalog = try CatalogDatabase(path: path)
        let count = CountPhotosInFolders(catalog: catalog)
        let totals = try await count.execute()
        print("\nThe root folder has \(totals[1] ?? 0) photos and videos, and \(totals.count) folders have a number.\n")
        row(["Task", "Median in ms", "Longest in ms"])
        row(["---", "---:", "---:"])

        try await measure("Reading what is directly in each folder", 20) { _ = try await catalog.photoCounts() }
        try await measure("The same, and adding up all subfolders", 20) { _ = try await count.execute() }
        let before = try await count.execute()
        try await measure("Finding out that no number has changed", 20) { _ = before == totals }

        // A clone is a new file for macOS, so nothing of it is cached yet.
        var uncached: [Double] = []
        for _ in 0..<5 {
            let clone = path + "-uncached"
            try FileManager.default.copyItem(atPath: path, toPath: clone)
            defer { for end in ["", "-wal", "-shm"] { unlink(clone + end) } }
            let count = CountPhotosInFolders(catalog: try CatalogDatabase(path: clone))
            uncached.append(milliseconds(try await clock.measure { _ = try await count.execute() }))
        }
        show("Counting everything, nothing cached", uncached)

        // Folders in all parts of the tree.
        let folderIDs = stride(from: Int64(1), to: Int64(SyntheticCatalog.folderCount), by: 199)
        let open = GetFolderContentsPage(store: catalog)
        for isCounting in [false, true] {
            let counting = Task {
                while isCounting, !Task.isCancelled { _ = try? await count.execute() }
            }
            let ending = isCounting ? ", while it counts all the time" : ""
            var opened: [Double] = []
            var labeled: [Double] = []
            for id in folderIDs {
                opened.append(milliseconds(try clock.measure { _ = try open.execute(folderID: id) }))
                labeled.append(milliseconds(try clock.measure {
                    _ = try catalog.setFolderColorLabel(folderID: id, label: isCounting ? .red : .blue)
                }))
            }
            counting.cancel()
            await counting.value
            show("Opening a folder" + ending, opened)
            show("Changing the label of a folder" + ending, labeled)
        }
    }

    private func measure(_ name: String, _ times: Int, _ body: () async throws -> Void) async throws {
        var results: [Double] = []
        for _ in 0..<times { results.append(milliseconds(try await clock.measure { try await body() })) }
        show(name, results)
    }

    private func show(_ name: String, _ times: [Double]) {
        row([name, String(format: "%.1f", median(times)), String(format: "%.1f", times.max() ?? 0)])
    }
}
