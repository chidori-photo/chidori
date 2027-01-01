import ChidoriDomain

/// What one call of `CatalogIndexer.takeNewNames` has compared to find out which folders only got another name
/// (issue #643).
///
/// Nothing else may keep it. What was read belongs to the folder that was there, not to its name. Once nobody looks
/// anymore, another folder can get that name, and its labels would end on photos that nobody has compared. So an
/// interruption costs everything that was read, and the next call begins anew.
struct ComparedFolders {
    struct Pair: Hashable {
        let goneID: Int64
        /// The canonical key of the new folder.
        let newKey: String

        init(_ gone: Folder, _ new: RelativePath) {
            goneID = gone.id
            newKey = new.canonicalKey
        }
    }

    /// What is the same in a folder that is gone and a new one.
    struct Likeness {
        /// The folders in the gone one that fit, and that one itself, by ID.
        var fitting: [Int64: FittingFolder] = [:]
        /// What was read in the new folder and is the photo that the catalog has, by item ID.
        var photos: [Int64: ComparedPhoto] = [:]

        /// Everything that was missing when the folders were compared and that the new one didn't have either.
        var absentItemIDs: Set<Int64> {
            fitting.values.reduce(into: []) { $0.formUnion($1.absentItemIDs) }
        }
    }

    struct FittingFolder {
        /// As `FolderLikeness.Fit.filesWithContent`.
        let filesWithContent: Int
        /// The known folders in it that have to fit too.
        let subfolders: [Folder]
        /// The missing items in it whose files the new folder doesn't have, also those in missing folders that it
        /// doesn't have. Found out when the folder was compared, never later: one that goes missing after
        /// that isn't absent.
        let absentItemIDs: Set<Int64>
    }

    let names: CatalogIndexer.PossibleNewNames
    var pairs: [Pair: Likeness] = [:]
    /// The new folders, and those in them, that couldn't be listed once.
    var failedFolders: Set<RelativePath> = []

    init(_ names: CatalogIndexer.PossibleNewNames) {
        self.names = names
    }

    func likeness(of old: Folder, and new: RelativePath) -> Likeness {
        pairs[Pair(old, new)] ?? Likeness()
    }
}
