import Testing
import ChidoriDomain
import ChidoriServices

extension CatalogStore {
    /// A folder and its subfolders that are there, as the catalog has them now.
    func folderWithSubfolders(_ folderID: Int64) throws -> FolderWithSubfolders {
        guard let folder = try folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        let present = try childFolders(parentID: folderID).filter { !$0.isMissing }
        return FolderWithSubfolders(folder: folder, subfolders: present)
    }
}

extension CatalogStore where Self: CatalogWriter {
    /// Saves a listing that began just now, as the tests that only need folders in the catalog do.
    @discardableResult
    func addSubfolders(_ listed: [ListedSubfolder], to folderID: Int64) throws -> FolderWithSubfolders {
        try #require(try addSubfolders(listed, ifUnchanged: folderWithSubfolders(folderID)))
    }
}
