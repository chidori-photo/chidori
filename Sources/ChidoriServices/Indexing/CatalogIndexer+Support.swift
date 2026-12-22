import ChidoriDomain

/// Shared path, mount and metadata-resolution helpers for `CatalogIndexer`.
extension CatalogIndexer {
    /// Lists a folder. An error that always means a disconnect is reported as
    /// one; any other must be judged by `requireConnection`.
    func listEntries(of folder: Folder, mountPath: String) async throws -> [FileEntry] {
        let fileSystem = self.fileSystem
        let path = Self.absolutePath(mountPath: mountPath, relative: folder.path)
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

    /// Finds a folder's items by their canonical path.
    ///
    /// A missing item can share its path with the item that took its place
    /// (decision 0017). The present one wins, or else the newest missing one.
    static func itemsByPath(_ items: [MediaItem]) throws -> [String: MediaItem] {
        var result: [String: MediaItem] = [:]
        result.reserveCapacity(items.count)
        for item in items {
            let key = item.path.canonicalKey
            guard let other = result[key] else {
                result[key] = item
                continue
            }
            guard item.isMissing || other.isMissing else {
                throw CatalogError.invalidStoredData
            }
            if other.isMissing, !item.isMissing || item.id > other.id {
                result[key] = item
            }
        }
        return result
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

    /// Finds a folder's direct subfolders by their canonical path.
    func subfoldersByPath(of folder: Folder) throws -> [String: Folder] {
        var result: [String: Folder] = [:]
        for child in try store.childFolders(parentID: folder.id) {
            guard result.updateValue(child, forKey: child.path.canonicalKey) == nil else {
                throw CatalogError.invalidStoredData
            }
        }
        return result
    }

    /// Forgets the second names of folders and files that the listing no longer
    /// shows at all. Those it still shows are saved with their current names.
    ///
    /// Returns how many folders changed.
    func forgetSecondNames(
        ofSubfolders subfolders: [String: Folder],
        items: [String: MediaItem],
        notIn listed: [ListedEntry],
        run: RunToken
    ) throws -> Int {
        let pairedFolders = subfolders.filter { $0.value.otherName != nil }
        let pairedItems = items.filter { $0.value.otherName != nil && !$0.value.isMissing }
        guard !pairedFolders.isEmpty || !pairedItems.isEmpty else {
            return 0
        }
        let folderKeys = Set(listed.filter { $0.entry.kind == .directory }.map(\.path.canonicalKey))
        let fileKeys = Set(listed.filter { $0.entry.kind == .regularFile }.map(\.path.canonicalKey))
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
            .filter { !fileKeys.contains($0.key) }
            .map { try MediaItemDraft(unchanged: $0.value, path: $0.value.path, otherName: nil) }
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
