import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// The numbers in the folder tree and in the Keyword List, measured with the same made-up catalog:
// how long does it take to count the photos and videos of all folders, and of all keywords, and
// does that hold up anything else?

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

        try await measureUncached("Counting everything, nothing cached") {
            _ = try await CountPhotosInFolders(catalog: $0).execute()
        }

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

    func keywordCounts() async throws {
        let catalog = try CatalogDatabase(path: path)
        let count = CountPhotosOfKeywords(catalog: catalog)
        let totals = try await count.execute()
        print("\n\(totals.count) keywords. The first has \(totals[1] ?? 0) photos and videos.\n")
        row(["Task", "Median in ms", "Longest in ms"])
        row(["---", "---:", "---:"])

        try await measure("Counting all keywords", 20) { _ = try await count.execute() }
        // As the app does it.
        try await measure("The same with the priority `utility`", 20) {
            _ = try await Task(priority: .utility) { try await count.execute() }.value
        }
        let before = try await count.execute()
        try await measure("Finding out that no number has changed", 20) { _ = before == totals }
        try await measureUncached("Counting everything, nothing cached") {
            _ = try await CountPhotosOfKeywords(catalog: $0).execute()
        }

        let keywords = PhotoKeywords(catalog: catalog, writer: catalog)
        // From all parts of the library. None has the keyword yet.
        let new = try KeywordChoice.new(KeywordPath(KeywordName("New")), inside: nil)
        for size in [1, 1_000] {
            let selections = try (0..<50).map { number in
                // Some are unsupported files.
                let items = try catalog.mediaItems(ids: (0..<size + 100).map { Int64(1 + number + $0 * 3_001) })
                return Array(items.filter(\.canGetKeywords).prefix(size))
            }
            for isCounting in [false, true] {
                let counting = Task(priority: .utility) {
                    while isCounting, !Task.isCancelled { _ = try? await count.execute() }
                }
                let photos = size == 1 ? "a photo" : "\(size) photos"
                let ending = isCounting ? ", while it counts all the time" : ""
                var added: [Double] = []
                var removed: [Double] = []
                for shown in selections {
                    var id: Int64?
                    added.append(milliseconds(try clock.measure {
                        id = try keywords.add([new], to: shown).photos.first?.keywordIDs.first
                    }))
                    guard let id else { throw CocoaError(.executableLoad) }
                    removed.append(milliseconds(try clock.measure { _ = try keywords.remove(id, from: shown) }))
                }
                counting.cancel()
                await counting.value
                show("Adding a keyword to \(photos)" + ending, added)
                show("Removing it from \(photos)" + ending, removed)
            }
        }
    }

    private func measureUncached(_ name: String, _ body: (CatalogDatabase) async throws -> Void) async throws {
        var results: [Double] = []
        for _ in 0..<5 {
            // A clone is a new file for macOS, so nothing of it is cached yet.
            let clone = path + "-uncached"
            try FileManager.default.copyItem(atPath: path, toPath: clone)
            defer { for end in ["", "-wal", "-shm"] { unlink(clone + end) } }
            let catalog = try CatalogDatabase(path: clone)
            results.append(milliseconds(try await clock.measure { try await body(catalog) }))
        }
        show(name, results)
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
