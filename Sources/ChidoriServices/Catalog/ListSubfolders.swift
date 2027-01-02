import ChidoriDomain

/// What listing a folder found out about its subfolders.
public struct SubfolderListing: Equatable, Sendable {
    public let folder: Folder
    /// All subfolders the catalog has now, except missing ones.
    public let subfolders: [Folder]
    /// Known subfolders that the listing shows and that were missing, are spelled
    /// differently now, or whose second name appeared or went away. They have the
    /// names from the listing.
    public let changed: [Folder]
    /// Known subfolders that the listing doesn't show. They may be gone.
    public let absent: [Folder]

    public init(
        folder: Folder,
        subfolders: [Folder],
        changed: [Folder],
        absent: [Folder]
    ) {
        self.folder = folder
        self.subfolders = subfolders
        self.changed = changed
        self.absent = absent
    }
}

/// Something new was saved about the folder or its subfolders during each listing, so none of them
/// could be saved. Listing it again later works.
public struct SubfoldersKeptChanging: Error, Equatable, Sendable {
    public let folderID: Int64

    public init(folderID: Int64) {
        self.folderID = folderID
    }
}

/// Use case: find the direct subfolders of a folder that the user expands in the
/// folder tree (#158, decision 0017 section 6).
///
/// It lists that one folder and reads nothing else. It isn't part of
/// `CatalogIndexer`, because it runs next to an index job or rescan and never
/// takes the run away from it: it has a small `NASReader` of its own, so it
/// doesn't wait for them, and it only adds folders to the catalog. Whatever could
/// disturb them, such as a new spelling or a folder that was deleted or came
/// back, is left to `CatalogIndexer.updateKnownSubfolders`.
///
/// A listing can take long, and a check can save something newer meanwhile. Then
/// the listing is thrown away (#1463). The folder is listed again, unless it is
/// indexed or missing by then.
///
/// If the listing fails, takes too long or is canceled, the catalog stays as it
/// was.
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

    /// How often a folder is listed, if something new is saved about it during each listing.
    private static let mostListings = 3

    /// Lists a folder and adds the subfolders that aren't in the catalog yet.
    ///
    /// Returns nil without reading anything if the folder isn't listed when it is
    /// expanded (`Folder.isListedWhenExpanded`). Also if that became so while it was
    /// listed: whoever indexed it or found it missing looks after it.
    /// - Throws: `IndexingError` if the volume or the folder can't be read,
    ///   `SubfoldersKeptChanging`, or `CancellationError`.
    public func execute(folderID: Int64) async throws -> SubfolderListing? {
        var folder = try knownFolder(folderID)
        var listings = 0
        // Never again for a folder that is indexed by now. A listing that begins then couldn't tell whether
        // somebody has looked since (`FolderWithSubfolders.isUnchanged`).
        while folder.isListedWhenExpanded {
            guard listings < Self.mostListings else {
                throw SubfoldersKeptChanging(folderID: folderID)
            }
            listings += 1
            if let listing = try await list(folder) {
                return listing
            }
            folder = try knownFolder(folderID)
        }
        return nil
    }

    private func knownFolder(_ id: Int64) throws -> Folder {
        guard let folder = try store.folder(id: id) else {
            throw CatalogError.folderNotFound(id)
        }
        return folder
    }

    /// Lists the folder once. Returns nil, and saves nothing, if something new was saved about it meanwhile.
    private func list(_ folder: Folder) async throws -> SubfolderListing? {
        guard let volume = try store.volume(id: folder.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        // Before the listing, so that the catalog can tell whether something was saved since.
        let children = try store.childFolders(parentID: folder.id)
        let before = FolderWithSubfolders(folder: folder, subfolders: children.filter { !$0.isMissing })
        let entries = try await listEntries(of: folder, on: volume)
        try Task.checkCancellation()

        let known = Dictionary(uniqueKeysWithValues: children.map { ($0.path.canonicalKey, $0) })
        let listed = CatalogIndexer.listedEntries(entries, of: .directory, in: folder) {
            known[$0]?.path
        }.map { ListedSubfolder(path: $0.path, otherName: $0.otherName) }
        guard let result = try writer.addSubfolders(listed, ifUnchanged: before) else {
            return nil
        }

        let present = Dictionary(
            uniqueKeysWithValues: result.subfolders.map { ($0.path.canonicalKey, $0) }
        )
        let listedKeys = Set(listed.map(\.path.canonicalKey))
        return SubfolderListing(
            folder: result.folder,
            subfolders: result.subfolders,
            changed: try listed.compactMap { subfolder in
                let key = subfolder.path.canonicalKey
                // One that isn't present now is missing, so it was known before.
                guard var folder = present[key] ?? known[key],
                      present[key]?.isListed(as: subfolder.path, otherName: subfolder.otherName) != true else {
                    return nil
                }
                try folder.updateNames(path: subfolder.path, otherName: subfolder.otherName)
                return folder
            },
            absent: result.subfolders.filter { !listedKeys.contains($0.path.canonicalKey) }
        )
    }

    /// Lists the folder, and makes sure that the volume wasn't mounted anew or
    /// unmounted meanwhile. Otherwise an empty listing could come from an outage.
    private func listEntries(of folder: Folder, on volume: Volume) async throws -> [FileEntry] {
        func connect() async throws -> VolumeMount {
            try await CatalogIndexer.connect(
                to: volume, for: folder.id, connection: connection, reader: reader
            ).mount
        }
        let mount = try await connect()
        let result: Result<[FileEntry], any Error>
        do {
            result = .success(try await CatalogIndexer.listEntries(
                of: folder, mountPath: mount.path, fileSystem: fileSystem, reader: reader
            ))
        } catch let error as CancellationError {
            throw error
        } catch IndexingError.fileSystemFailure(let folderID, .timedOut) {
            // Checking the connection could take just as long again.
            throw IndexingError.fileSystemFailure(folderID: folderID, error: .timedOut)
        } catch {
            result = .failure(error)
        }
        do {
            guard try await connect() == mount else {
                throw IndexingError.volumeDisconnected(folderID: folder.id)
            }
        } catch IndexingError.volumeUnavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        }
        return try result.get()
    }
}
