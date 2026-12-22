import ChidoriDomain

/// Shared path, mount and metadata-resolution helpers for `CatalogIndexer`.
extension CatalogIndexer {
    /// Lists a folder. An error that always means a disconnect is reported as
    /// one; any other must be judged by `requireConnection`.
    func listEntries(of folder: Folder, mountPath: String) async throws -> [FileEntry] {
        try await Self.listEntries(of: folder, mountPath: mountPath, fileSystem: fileSystem, reader: reader)
    }

    /// The same for `ListSubfolders`, which has a reader of its own.
    static func listEntries(
        of folder: Folder,
        mountPath: String,
        fileSystem: any FileSystem,
        reader: NASReader
    ) async throws -> [FileEntry] {
        let path = absolutePath(mountPath: mountPath, relative: folder.path)
        do {
            return try await reader.read { try fileSystem.listDirectory(atPath: path) }
        } catch NASReadError.timedOut {
            throw IndexingError.fileSystemFailure(folderID: folder.id, error: .timedOut)
        } catch FileSystemError.unavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        } catch let error as FileSystemError {
            throw IndexingError.fileSystemFailure(folderID: folder.id, error: error)
        }
    }

    /// Reads a file's metadata, or returns nil if the file can't be decoded or
    /// took too long.
    ///
    /// The caller must then call `requireConnection`: a disconnected NAS makes
    /// good files look undecodable too.
    static func readMedia(
        entryName: String,
        absolutePath: String,
        decoder: any ImageDecoder,
        reader: NASReader
    ) async throws -> ResolvedMedia? {
        do {
            switch EntryClassifier.mediaKind(forFileName: entryName) {
            case .photo:
                let metadata = try await reader.read {
                    try decoder.photoMetadata(atPath: absolutePath)
                }
                return ResolvedMedia(kind: .photo, metadata: .photo(metadata))
            case .video:
                let metadata = try await reader.read {
                    try decoder.videoMetadata(atPath: absolutePath)
                }
                return ResolvedMedia(kind: .video, metadata: .video(metadata))
            case .unsupported:
                return .unsupported
            }
        } catch ImageDecodingError.toolUnavailable {
            throw IndexingError.imageDecoderUnavailable
        } catch is ImageDecodingError {
            return nil
        } catch NASReadError.timedOut {
            return nil
        }
    }

    /// Reads one file's metadata for a rescan.
    func resolveMedia(
        entryName: String,
        absolutePath: String,
        folder: Folder,
        connection: RunConnection
    ) async throws -> ResolvedMedia {
        if let media = try await Self.readMedia(
            entryName: entryName,
            absolutePath: absolutePath,
            decoder: decoder,
            reader: reader
        ) {
            return media
        }
        try await requireConnection(connection, after: folder)
        return .unsupported
    }

    /// A folder's listing next to what the catalog has. Index jobs and rescans
    /// both start from this, so that they come to the same result.
    struct Comparison {
        /// The folder's items when it was listed, missing ones included.
        let items: [MediaItem]
        /// The same items by canonical path. A missing item can share its path
        /// with others.
        let itemsByPath: [String: [MediaItem]]
        /// Direct subfolders by canonical path, missing ones included.
        let subfolders: [String: Folder]
        // Both are sorted by name, so results don't depend on the order in
        // which the filesystem adapter lists them.
        let listedFolders: [ListedEntry]
        let listedFiles: [ListedEntry]

        /// The item that a listed file belongs to, or nil if it needs a new one.
        func item(for listed: ListedEntry) -> MediaItem? {
            let sameName = itemsByPath[listed.path.canonicalKey] ?? []
            let owner = KnownFile.owner(
                ofFileWithSize: listed.fileSize,
                modifiedAt: listed.modifiedAt,
                among: sameName.map { KnownFile($0) }
            )
            return owner.flatMap { owner in sameName.first { $0.id == owner.itemID } }
        }

        /// What the catalog has as present, but the listing doesn't show.
        var absence: Absence {
            let folderKeys = Set(listedFolders.map(\.path.canonicalKey))
            let fileKeys = Set(listedFiles.map(\.path.canonicalKey))
            var absence = Absence()
            absence.folders = subfolders.values
                .filter { !$0.isMissing && !folderKeys.contains($0.path.canonicalKey) }
                .sorted { $0.id < $1.id }
            for item in items where !item.isMissing {
                if !fileKeys.contains(item.path.canonicalKey) {
                    absence.items.append(item)
                } else if item.kind != .unsupported, item.fileSize > 0 {
                    absence.readableFiles.append(item.path)
                }
            }
            return absence
        }
    }

    /// Compares a folder's listing with the catalog.
    func compare(_ entries: [FileEntry], with folder: Folder) throws -> Comparison {
        let items = try store.mediaItems(inFolder: folder.id)
        let itemsByPath = Dictionary(grouping: items, by: \.path.canonicalKey)
        guard itemsByPath.values.allSatisfy({ $0.count { !$0.isMissing } <= 1 }) else {
            throw CatalogError.invalidStoredData
        }
        var subfolders: [String: Folder] = [:]
        for child in try store.childFolders(parentID: folder.id) {
            guard subfolders.updateValue(child, forKey: child.path.canonicalKey) == nil else {
                throw CatalogError.invalidStoredData
            }
        }
        return Comparison(
            items: items,
            itemsByPath: itemsByPath,
            subfolders: subfolders,
            listedFolders: Self.listedEntries(entries, of: .directory, in: folder) {
                subfolders[$0]?.path
            },
            listedFiles: Self.listedEntries(entries, of: .regularFile, in: folder) { key in
                let sameName = itemsByPath[key] ?? []
                return (sameName.first { !$0.isMissing } ?? sameName.last)?.path
            }
        )
    }

    /// The folders or files in one listing, each path once.
    ///
    /// Leaves out junk and malformed names. Of two names that differ only by
    /// case or Unicode form, one is used (`ListedPath`).
    /// - Parameter catalogPath: Finds the path as the catalog spells it, by its
    ///   canonical key.
    static func listedEntries(
        _ entries: [FileEntry],
        of kind: FileEntryKind,
        in folder: Folder,
        catalogPath: (String) -> RelativePath?
    ) -> [ListedEntry] {
        var named: [FileEntry] = []
        var paths: [RelativePath] = []
        for entry in entries where entry.kind == kind && !EntryClassifier.isJunk(name: entry.name) {
            if let path = childPath(of: folder.path, component: entry.name) {
                named.append(entry)
                paths.append(path)
            }
        }
        return ListedPath.resolve(paths, catalogPath: catalogPath).map {
            ListedEntry(entry: named[$0.index], path: $0.path, otherName: $0.otherName)
        }
    }

    /// Forgets the second names of folders and files that the listing no longer
    /// shows at all. Those it still shows are saved with their current names.
    ///
    /// Missing folders are left out, because saving a folder's names also brings
    /// it back.
    /// Returns how many folders changed.
    func forgetSecondNames(notIn comparison: Comparison, run: RunToken) throws -> Int {
        let pairedFolders = comparison.subfolders.filter { $0.value.otherName != nil && !$0.value.isMissing }
        let pairedItems = comparison.items.filter { $0.otherName != nil && !$0.isMissing }
        guard !pairedFolders.isEmpty || !pairedItems.isEmpty else {
            return 0
        }
        let folderKeys = Set(comparison.listedFolders.map(\.path.canonicalKey))
        let fileKeys = Set(comparison.listedFiles.map(\.path.canonicalKey))
        var changedFolders = 0
        for (key, folder) in pairedFolders where !folderKeys.contains(key) {
            // `.notIndexed` never changes the state of a known folder.
            _ = try currentWriter(for: run).upsertFolder(
                volumeID: folder.volumeID,
                parentID: folder.parentID,
                path: folder.path,
                indexState: .notIndexed
            )
            changedFolders += 1
        }
        let drafts = try pairedItems
            .filter { !fileKeys.contains($0.path.canonicalKey) }
            .map { try MediaItemDraft(unchanged: $0, path: $0.path, otherName: nil) }
        try currentWriter(for: run).upsertMediaItems(drafts)
        return changedFolders
    }

    /// Joins the volume mount path with a root-relative display path.
    static func absolutePath(mountPath: String, relative: RelativePath) -> String {
        VolumeMountPath.absolutePath(mountPath: mountPath, relative: relative)
    }

    /// Builds a direct child path from a filesystem entry name.
    ///
    /// Entry names come from the NAS and are untrusted: names containing `/`,
    /// empty names, and `.`/`..` are rejected as malformed rather than treated
    /// as multi-component paths.
    static func childPath(of parent: RelativePath, component: String) -> RelativePath? {
        guard !component.isEmpty,
              component != ".",
              component != "..",
              !component.unicodeScalars.contains("/") else {
            return nil
        }
        return try? RelativePath(parent.displayPath + "/" + component)
    }
}
