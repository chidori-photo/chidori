import ChidoriDomain

/// One folder row in the library browser, with its nesting depth.
public struct LibraryFolderRow: Equatable, Sendable {
    public let folder: Folder
    public let depth: Int

    public init(folder: Folder, depth: Int) {
        self.folder = folder
        self.depth = depth
    }
}

/// Use case: list the known folder tree parent-first for browsing.
public struct GetLibraryFolders: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute() throws -> [LibraryFolderRow] {
        []
    }
}

/// One folder and the media items currently cataloged inside it.
public struct FolderContents: Equatable, Sendable {
    public let folder: Folder
    public let items: [MediaItem]

    public init(folder: Folder, items: [MediaItem]) {
        self.folder = folder
        self.items = items
    }
}

/// Use case: read a folder and its currently cataloged items.
public struct GetFolderContents: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute(folderID: Int64) throws -> FolderContents {
        throw CatalogError.folderNotFound(folderID)
    }
}
