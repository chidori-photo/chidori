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
