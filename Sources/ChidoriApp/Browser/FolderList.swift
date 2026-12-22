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

    /// Pass the list that is shown now as `previous`. The parts of its tree that
    /// didn't change are used again, so showing the new one takes less time.
    init(rows: [LibraryFolderRow] = [], previous: FolderList? = nil) {
        self.rows = rows
        nodes = LibraryFolderOutline.nodes(from: rows, reusing: previous?.nodes ?? [])
    }

    /// This list with another color label on one folder.
    func settingColorLabel(_ label: Label?, of folderID: Int64) -> FolderList {
        guard let index = rows.firstIndex(where: { $0.folder.id == folderID }) else {
            return self
        }
        var folder = rows[index].folder
        folder.setColorLabel(label)
        var changed = rows
        changed[index] = LibraryFolderRow(folder: folder, depth: rows[index].depth)
        return FolderList(rows: changed, previous: self)
    }
}
