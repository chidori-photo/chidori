import ChidoriDomain

/// Shared path, mount and metadata-resolution helpers for `CatalogIndexer`.
extension CatalogIndexer {
    /// Lists a folder, distinguishing a genuine filesystem error from a volume
    /// that unmounted or remounted while the job was running.
    func listEntries(
        at path: String,
        folderID: Int64,
        volume: Volume,
        mountPath: String
    ) throws -> [FileEntry] {
        do {
            return try fileSystem.listDirectory(atPath: path)
        } catch let error as FileSystemError {
            let stillMounted = VolumeMountPath.resolve(volume, using: mountResolver) == mountPath
            if error == .unavailable || !stillMounted {
                throw IndexingError.volumeDisconnected(folderID: folderID)
            }
            throw IndexingError.fileSystemFailure(folderID: folderID, error: error)
        }
    }

    static func resolveMedia(
        entryName: String,
        absolutePath: String,
        folderID: Int64,
        volume: Volume,
        mountPath: String,
        decoder: any ImageDecoder,
        mountResolver: any VolumeMountResolver
    ) async throws -> ResolvedMedia {
        switch EntryClassifier.mediaKind(forFileName: entryName) {
        case .photo:
            do {
                let metadata = try await decoder.photoMetadata(atPath: absolutePath)
                return ResolvedMedia(kind: .photo, metadata: .photo(metadata))
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch is CancellationError {
                throw CancellationError()
            } catch is ImageDecodingError {
                try ensureStillMounted(
                    volume: volume,
                    mountPath: mountPath,
                    folderID: folderID,
                    mountResolver: mountResolver
                )
                // Undecodable or timed-out photos remain visible as unsupported
                // items instead of disappearing from the catalog.
                return ResolvedMedia(kind: .unsupported, metadata: .unsupported)
            }
        case .video:
            do {
                let metadata = try await decoder.videoMetadata(atPath: absolutePath)
                return ResolvedMedia(kind: .video, metadata: .video(metadata))
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch is CancellationError {
                throw CancellationError()
            } catch is ImageDecodingError {
                try ensureStillMounted(
                    volume: volume,
                    mountPath: mountPath,
                    folderID: folderID,
                    mountResolver: mountResolver
                )
                return ResolvedMedia(kind: .unsupported, metadata: .unsupported)
            }
        case .unsupported:
            return ResolvedMedia(kind: .unsupported, metadata: .unsupported)
        }
    }

    /// A decode failure is only treated as an unsupported-file fallback when
    /// the volume is still mounted at the same path; otherwise it may be a
    /// disconnect and must interrupt the job instead of persisting a false
    /// unsupported item.
    static func ensureStillMounted(
        volume: Volume,
        mountPath: String,
        folderID: Int64,
        mountResolver: any VolumeMountResolver
    ) throws {
        guard VolumeMountPath.resolve(volume, using: mountResolver) == mountPath else {
            throw IndexingError.volumeDisconnected(folderID: folderID)
        }
    }

    /// Joins the volume mount path with a root-relative display path.
    static func absolutePath(mountPath: String, relative: RelativePath) -> String {
        let scalars = Array(mountPath.unicodeScalars)
        var count = scalars.count
        while count > 1 && scalars[count - 1] == "/" {
            count -= 1
        }
        var base = ""
        for scalar in scalars[..<count] {
            base.unicodeScalars.append(scalar)
        }
        if base == "/" {
            return "/" + relative.displayPath
        }
        return base + "/" + relative.displayPath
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
