import ChidoriDomain

/// What the listings of a folder say about those in it that may only have got another name (issue #643).
extension CatalogIndexer {
    /// Folders that a listing no longer shows, and new ones next to them. Each can be each.
    struct PossibleNewNames {
        let gone: [Folder]
        let new: [ListedEntry]
    }

    /// Notes which folders a listing no longer shows and which are new, and returns them if they can be compared.
    ///
    /// Every listing of a folder goes through this. It forgets what was compared before, except for folders that are
    /// still gone and still new. Otherwise that could count for another folder with the same name later.
    func noteListing(of folderID: Int64, gone: [Folder], new: [ListedEntry]) -> PossibleNewNames? {
        guard !gone.isEmpty, !new.isEmpty,
              gone.count <= Self.mostFoldersToCompare, new.count <= Self.mostFoldersToCompare else {
            comparedFolders[folderID] = nil
            return nil
        }
        comparedFolders[folderID]?.keepOnly(gone: gone, new: new.map(\.path))
        return PossibleNewNames(gone: gone, new: new)
    }
}
