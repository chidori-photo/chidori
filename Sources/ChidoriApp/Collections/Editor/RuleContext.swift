import ChidoriDomain

/// What the rules of a smart collection can name now.
struct RuleContext {
    let keywords: KeywordTree
    let folders: FolderList
    /// Nil if they couldn't be read.
    let collections: CollectionTree?
    /// The folders that the saved rules name, because the list leaves out some that are missing.
    var namedFolders: [Int64: Folder] = [:]

    func hasKeyword(_ id: Int64) -> Bool { keywords.keyword(id: id) != nil }

    func folder(_ id: Int64) -> Folder? { folders.known([id]).first ?? namedFolders[id] }

    func collection(_ id: Int64) -> CollectionReference? {
        collections?.collections.first { $0.id == id }
    }
}
