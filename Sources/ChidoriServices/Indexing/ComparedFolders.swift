import ChidoriDomain

/// What chidori has compared in one folder of the library to find out which folders in it only got another name
/// (issue #643), for going on after an interruption. In a large folder, that takes longer than the time between
/// two opened folders.
///
/// It may be old when it is used. Had the folder got its new name right when something was compared, its labels
/// would be in the same places now. What changed since is an ordinary change in a known folder, and the next
/// checks find it.
///
/// It is forgotten once the folder was decided about, for a new folder that a listing no longer shows or an old one
/// that it shows again, and when chidori quits. Every listing of the folder says so itself
/// (`CatalogIndexer.noteListing`): otherwise, another folder that gets a name later could pass for the one that was
/// read, and labels could end on photos that nobody has compared.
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

    /// What is known about a folder that is gone and a new one.
    struct Likeness {
        /// Whether something in them differs. Then nothing else here counts.
        var isDifferent = false
        /// The folders in the gone one that fit, and that one itself, by ID.
        var fitting: [Int64: FittingFolder] = [:]
        /// What was read in the new folder and is the photo that the catalog has, by item ID.
        var photos: [Int64: ComparedPhoto] = [:]
        /// The items whose files couldn't be read there once.
        var failedItemIDs: Set<Int64> = []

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

    var pairs: [Pair: Likeness] = [:]
    /// The new folders, and those in them, that couldn't be listed once.
    var failedFolders: Set<RelativePath> = []

    /// Forgets all pairs but those of these folders, because others aren't gone or aren't there anymore.
    mutating func keepOnly(gone: [Folder], new: [RelativePath]) {
        let (goneIDs, keys) = (Set(gone.map(\.id)), Set(new.map(\.canonicalKey)))
        pairs = pairs.filter { goneIDs.contains($0.key.goneID) && keys.contains($0.key.newKey) }
        failedFolders = failedFolders.filter { failed in new.contains { failed == $0 || failed.isInside($0) } }
    }
}
