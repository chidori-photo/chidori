import ChidoriDomain

/// What listing a folder found out about its subfolders.
public struct SubfolderListing: Equatable, Sendable {
    public let folder: Folder
    /// All subfolders the catalog has now, except missing ones.
    public let subfolders: [Folder]
    /// Known subfolders whose name is spelled differently now, or whose second
    /// name appeared or went away.
    public let renamed: [ListedSubfolder]
    /// Known subfolders that the listing doesn't show. They may be gone.
    public let absent: [Folder]
}

/// Use case: find the direct subfolders of a folder that the user expands in the
/// folder tree (#158).
public struct ListSubfolders: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter
    private let fileSystem: any FileSystem
    private let connection: any VolumeConnection
    private let reader: NASReader

    public init(
        store: any CatalogStore,
        writer: any CatalogWriter,
        fileSystem: any FileSystem,
        connection: any VolumeConnection,
        reader: NASReader
    ) {
        self.store = store
        self.writer = writer
        self.fileSystem = fileSystem
        self.connection = connection
        self.reader = reader
    }

    public func execute(folderID: Int64) async throws -> SubfolderListing? {
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        return SubfolderListing(folder: folder, subfolders: [], renamed: [], absent: [])
    }
}
