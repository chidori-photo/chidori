import ChidoriDomain
import ChidoriServices

/// Answers for fakes and other small stores in tests and benchmarks, which then only need the
/// functions that they are about.
///
/// A store that asks for `ConnectionCheckCatalog` beside `CatalogStore` gets these, so it only
/// implements the connection-check reads that its test is about.
public extension ConnectionCheckCatalog where Self: CatalogStore {
    func childFolders(parentID: Int64) throws -> [Folder] {
        try folders().filter { $0.parentID == parentID }.sorted { $0.id < $1.id }
    }

    func randomPresentItemPath(
        using random: inout SplitMix64,
        outside folderIDs: [Int64],
        notDirectlyIn folderID: Int64?
    ) throws -> RelativePath? {
        let folders = try folders()
        let excluded = folders.filter { folderIDs.contains($0.id) }.map(\.path)
        return try folders
            .flatMap { try mediaItems(inFolder: $0.id) }
            .filter { item in
                !item.isMissing && item.fileSize > 0 && item.kind != .unsupported
                    && item.folderID != folderID
                    && !excluded.contains { item.path.isInside($0) }
            }
            .randomElement(using: &random)?.path
    }
}
