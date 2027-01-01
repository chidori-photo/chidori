import ChidoriDomain
import ChidoriServices

/// All known folders together with the tree that shows them.
///
/// Building the tree for tens of thousands of folders takes too long for the
/// main actor, so create a list with rows only in a detached task. A list never
/// changes afterwards, which is why it is `Sendable` and can be handed over. It
/// is a class so that `===` tells at once whether two lists are the same one.
final class FolderList: Sendable {
    /// Parent first.
    let rows: [LibraryFolderRow]
    let nodes: [OutlineNodeSnapshot<Int64>]
    /// Where each folder is in `rows`.
    private let indexesByID: [Int64: Int]
    /// How much inside each folder is indexed.
    let marks: FolderTreeMarks
    /// Whether some folder may have subfolders that nobody has looked for yet.
    let mayMissFolders: Bool
    /// How many lists were built one from the other up to this one. Building takes time
    /// for all folders, so tests count it.
    let buildCount: Int

    /// Pass the list that is shown now as `previous`. The parts of its tree that
    /// didn't change are used again, so showing the new one takes less time.
    init(rows: [LibraryFolderRow] = [], previous: FolderList? = nil) {
        self.rows = rows
        buildCount = (previous?.buildCount ?? 0) + 1
        // No two folders have the same ID. `uniquingKeysWith` would decide which
        // one counts.
        indexesByID = Dictionary(
            zip(rows.lazy.map(\.folder.id), rows.indices),
            uniquingKeysWith: { first, _ in first }
        )
        marks = FolderTreeMarks(parentFirst: rows.lazy.map(\.folder))
        mayMissFolders = rows.contains(where: \.folder.mayHaveMoreSubfolders)
        nodes = LibraryFolderOutline.nodes(from: rows, marks: marks, reusing: previous?.nodes ?? [])
    }

    /// The folders among these that are in the list.
    func known(_ folderIDs: [Int64]) -> [Folder] {
        folderIDs.compactMap { id in indexesByID[id].map { rows[$0].folder } }
    }

    /// The folder with this path, in any spelling that the catalog takes for the same (domain invariant D4).
    func folder(at path: RelativePath) -> Folder? {
        rows.first { $0.folder.path.canonicalKey == path.canonicalKey }?.folder
    }

    /// What Index Folder does with these folders, or nil if none of them can be
    /// indexed.
    func indexAction(for folderIDs: [Int64]) -> LibraryIndexAction? {
        // Indexing reads the folders on the NAS, so missing ones are left out.
        let folders = known(folderIDs).filter { !$0.isMissing }
        let hasUnfinished = folders.contains { marks.hasUnfinished(in: $0) }
        // Everything is inside the root folder, so it doesn't matter what else is
        // selected.
        if let root = folders.first(where: \.isRoot) {
            guard hasUnfinished else {
                return .reindexEverything
            }
            return marks.hasIndexed(in: root) ? .indexRemaining : .indexEverything
        }
        guard !folders.isEmpty else {
            return nil
        }
        return .indexFolders(FoldersToIndex(ids: folders.map(\.id), hasUnfinished: hasUnfinished))
    }

    /// What Check Folder for Changes does with these folders, or nil if there is nothing to check:
    /// neither they nor anything inside them was ever indexed. The root folder has everything inside
    /// it, so for that it is the check of all folders, which also counts as the daily one.
    func checkAction(for folderIDs: [Int64]) -> LibraryIndexAction? {
        let folders = known(folderIDs).filter { folder in
            guard folder.isMissing else { return marks.hasIndexed(in: folder) }
            // A check looks for a missing folder again, but only where the one above it is there.
            return folder.parentID.map { known([$0]).first?.isMissing == false } ?? false
        }
        guard !folders.isEmpty else {
            return nil
        }
        return folders.contains(where: \.isRoot) ? .checkForChanges : .checkFolders(folders.map(\.id))
    }

    /// This list with other color labels on some folders, by their ID. A nil inside removes one.
    func settingColorLabels(_ labels: [Int64: Label?]) -> FolderList {
        var changed = rows
        var hasChanged = false
        for (id, label) in labels {
            guard let index = indexesByID[id] else { continue }
            var folder = rows[index].folder
            folder.setColorLabel(label)
            changed[index] = LibraryFolderRow(folder: folder, depth: rows[index].depth)
            hasChanged = true
        }
        return hasChanged ? FolderList(rows: changed, previous: self) : self
    }

    /// This list with the subfolders that a listing found. Returns the same list
    /// if it shows all of them already.
    ///
    /// Folders that are shown already keep their state, because this list may have
    /// been read after the listing. Only their triangle comes back if they may
    /// have subfolders by now.
    func showing(_ listing: SubfolderListing) -> FolderList {
        guard let index = rows.firstIndex(where: { $0.folder.id == listing.folder.id }) else {
            return self
        }
        let depth = rows[index].depth
        // Rows are parent first, so everything inside the folder follows it.
        let inside = rows[(index + 1)...].prefix { $0.depth > depth }
        let listed = Dictionary(uniqueKeysWithValues: listing.subfolders.map { ($0.id, $0) })
        let shownIDs = Set(inside.lazy.filter { $0.depth == depth + 1 }.map(\.folder.id))
        // In the same order as `GetLibraryFolders`.
        var new = listing.subfolders
            .filter { !shownIDs.contains($0.id) }
            .sorted { $0.path.isBeforeInTree($1.path) }[...]

        var changed = Array(rows[..<index])
        changed.reserveCapacity(rows.count + new.count)
        var folder = rows[index].folder
        // Fails only if the folder has gone missing since, and then it has no
        // known subfolders.
        try? folder.markSubfoldersKnown()
        changed.append(LibraryFolderRow(folder: folder, depth: depth))
        for row in inside {
            guard row.depth == depth + 1 else {
                changed.append(row)
                continue
            }
            while let next = new.first, next.path.isBeforeInTree(row.folder.path) {
                changed.append(LibraryFolderRow(folder: next, depth: depth + 1))
                new.removeFirst()
            }
            var shown = row.folder
            if shown.indexState == .notIndexed, listed[shown.id]?.subfoldersKnown == false {
                shown.forgetSubfolders()
            }
            changed.append(LibraryFolderRow(folder: shown, depth: row.depth))
        }
        changed += new.map { LibraryFolderRow(folder: $0, depth: depth + 1) }
        changed += rows[inside.endIndex...]
        return changed == rows ? self : FolderList(rows: changed, previous: self)
    }
}
