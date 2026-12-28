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

    /// Reads a listed file's metadata, its fingerprint, or both.
    ///
    /// The fingerprint comes last. It counts only if the file is still the listed one
    /// by then (`ContentHasher`), so the metadata are of the same file too.
    ///
    /// If `needsConnectionCheck` is set, the caller must call `requireConnection`
    /// before it uses the result: a disconnected NAS makes good files look damaged. A
    /// file that changed since it was listed needs none, because the NAS has just
    /// answered. The next check lists it as it is then.
    static func read(
        _ listed: ListedFile,
        atPath absolutePath: String,
        in folder: Folder,
        readsMedia: Bool,
        readsFingerprint: Bool,
        ffprobe: FFprobeUse,
        decoder: any ImageDecoder,
        contentHasher: any ContentHasher,
        reader: NASReader
    ) async throws -> FileReading {
        var reading = FileReading()
        if readsMedia {
            do {
                switch EntryClassifier.mediaKind(forFileName: listed.path.lastComponent) {
                case .photo:
                    reading.media = ResolvedMedia(kind: .photo, metadata: .photo(try await reader.read {
                        try decoder.photoMetadata(atPath: absolutePath)
                    }))
                case .video where ffprobe == .isMissing:
                    reading.media = .unsupported
                    reading.lacksFFprobe = true
                case .video:
                    // `reader` stops waiting for a read, but can't end it. This ends
                    // the video's process, however the wait ended.
                    let cancellation = ReadCancellation()
                    defer { cancellation.cancel() }
                    do {
                        reading.media = ResolvedMedia(kind: .video, metadata: .video(try await reader.read {
                            try decoder.videoMetadata(atPath: absolutePath, cancellation: cancellation)
                        }))
                    } catch ImageDecodingError.toolUnavailable where ffprobe == .optional {
                        reading.media = .unsupported
                        reading.lacksFFprobe = true
                    }
                case .unsupported:
                    reading.media = .unsupported
                }
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch where error is ImageDecodingError || error as? NASReadError == .timedOut {
                reading.media = .unsupported
                reading.needsConnectionCheck = true
            }
        }
        if readsFingerprint {
            do {
                reading.fingerprint = try await reader.read {
                    try contentHasher.quickFingerprint(
                        atPath: absolutePath, size: listed.fileSize, modifiedAt: listed.modifiedAt
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch ContentHashingError.unavailable {
                throw IndexingError.volumeDisconnected(folderID: folder.id)
            } catch ContentHashingError.fileChanged {
            } catch {
                reading.needsConnectionCheck = true
            }
        }
        return reading
    }

    /// The same for one file of a rescan, with the connection check.
    func read(
        _ listed: ListedFile,
        in folder: Folder,
        connection: RunConnection,
        readsMedia: Bool,
        readsFingerprint: Bool,
        ffprobe: FFprobeUse = .required
    ) async throws -> FileReading {
        let reading = try await Self.read(
            listed,
            atPath: Self.absolutePath(mountPath: connection.mount.path, relative: listed.path),
            in: folder,
            readsMedia: readsMedia,
            readsFingerprint: readsFingerprint,
            ffprobe: ffprobe,
            decoder: decoder,
            contentHasher: contentHasher,
            reader: reader
        )
        if reading.needsConnectionCheck {
            try await requireConnection(connection, after: folder)
        }
        if reading.showsThatNASAnswers(listed) {
            connection.readFiles.add(listed.path)
        }
        return reading
    }

    /// The same for a check for changes, which goes on without ffprobe (decision 0017). It
    /// takes a video for one that can't be read then, and remembers that in `rescan`, so
    /// that no other video starts a process in vain.
    func read(
        _ listed: ListedFile,
        in folder: Folder,
        connection: RunConnection,
        readsMedia: Bool,
        readsFingerprint: Bool,
        rescan: inout ScheduledRescan
    ) async throws -> FileReading {
        let reading = try await read(
            listed, in: folder, connection: connection, readsMedia: readsMedia, readsFingerprint: readsFingerprint,
            ffprobe: rescan.ffprobe
        )
        if reading.lacksFFprobe {
            rescan.lacksFFprobe = true
        }
        return reading
    }

    /// Call it once everything else of a check is done and saved. Throws
    /// `IndexingError.imageDecoderUnavailable` if videos wait for ffprobe.
    func requireFFprobe(for rescan: ScheduledRescan) throws {
        if rescan.lacksFFprobe {
            throw IndexingError.imageDecoderUnavailable
        }
    }

    /// Describes a listed file for the catalog. `owner` is the item it belongs to
    /// (`Comparison.item(for:fingerprint:)`).
    ///
    /// Every new item is provisional until matching has compared it, and so is one
    /// that takes over another file. One that keeps its photo keeps its mark.
    func draft(
        for listed: ListedFile,
        as reading: FileReading,
        owner: MediaItem?,
        in folder: Folder
    ) throws -> MediaItemDraft {
        let isUnchanged = owner.map(listed.isFile) ?? false
        // An item with a label or keywords then takes over a time that differs by less than a
        // second. Otherwise it would be in doubt again at each check.
        let isProven = owner?.isAnnotated == true && reading.fingerprint != nil
        let isSamePhoto = isUnchanged || owner?.isAnnotated == true
        // What is known about the same file is still true. For a changed one it isn't, and
        // the video would count as read.
        let media = reading.lacksFFprobe && isUnchanged ? nil : reading.media
        return try MediaItemDraft(
            volumeID: folder.volumeID,
            folderID: folder.id,
            kind: media?.kind ?? owner?.kind ?? .unsupported,
            path: listed.path,
            metadata: media?.metadata ?? owner?.metadata ?? .unsupported,
            fileSize: listed.fileSize,
            modifiedAt: isUnchanged && !isProven ? owner?.modifiedAt ?? listed.modifiedAt : listed.modifiedAt,
            dateAdded: clock.nowMilliseconds(),
            contentFingerprint: reading.fingerprint,
            isProvisional: isSamePhoto ? owner?.isProvisional ?? true : true,
            otherName: listed.otherName
        )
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
        /// The missing items with a listed name that have a twin (`CatalogStore.itemIDsWithTwins`).
        let missingIDsWithTwins: Set<Int64>
        // Both are sorted by name, so results don't depend on the order in
        // which the filesystem adapter lists them.
        let listedFolders: [ListedEntry]
        let listedFiles: [ListedFile]
        /// Files that are listed without their size or modification time. They are
        /// there, so their items stay as they are, and new ones wait for a listing
        /// that says both. The caller checks the connection, as after any failed read.
        let unreadableFiles: [RelativePath]

        /// The canonical paths of all files in the listing.
        var fileKeys: Set<String> {
            Set((listedFiles.map(\.path) + unreadableFiles).map(\.canonicalKey))
        }

        /// The item that a listed file belongs to, or nil if it needs a new one. A
        /// labeled item takes over a changed file only if `fingerprint` says that it
        /// is the same photo.
        func item(for listed: ListedFile, fingerprint: ContentFingerprint? = nil) -> MediaItem? {
            let sameName = itemsByPath[listed.path.canonicalKey] ?? []
            let owner = KnownFile.owner(
                ofFileWithSize: listed.fileSize,
                modifiedAt: listed.modifiedAt,
                fingerprint: fingerprint,
                among: sameName.map { KnownFile($0) }
            )
            return owner.flatMap { owner in sameName.first { $0.id == owner.itemID } }
        }

        /// The present item with the name of a listed file, whether or not it is its.
        func presentItem(named listed: ListedFile) -> MediaItem? {
            itemsByPath[listed.path.canonicalKey]?.first { !$0.isMissing }
        }

        /// Whether only a fingerprint can tell if a labeled photo is still there, or back.
        /// Without one of its own, nothing is known about it (decision 0017).
        func needsFingerprint(_ listed: ListedFile) -> Bool {
            guard let item = item(for: listed) else {
                return presentItem(named: listed)?.contentFingerprint != nil
            }
            return isInDoubt(listed, as: item)
        }

        /// Whether a file with the size and time of `item`, to which it seems to belong, may
        /// be another photo. If its fingerprint can't be read, nothing is decided: the file
        /// is left out, and the next check tries again.
        ///
        /// Whether a present item has a twin is up to scheduled rescans, because they would
        /// read all of these again each time (`findTwins`).
        func isInDoubt(_ listed: ListedFile, as item: MediaItem?) -> Bool {
            guard let item, listed.isFile(of: item) else {
                return false
            }
            return KnownFile(item).needsProof(
                ofFileModifiedAt: listed.modifiedAt, hasTwin: missingIDsWithTwins.contains(item.id)
            )
        }

        /// What the catalog has as present, but the listing doesn't show.
        var absence: Absence {
            let folderKeys = Set(listedFolders.map(\.path.canonicalKey))
            let fileKeys = fileKeys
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
        var listedFiles: [ListedFile] = []
        var unreadableFiles: [RelativePath] = []
        let files = Self.listedEntries(entries, of: .regularFile, in: folder) { key in
            let sameName = itemsByPath[key] ?? []
            return (sameName.first { !$0.isMissing } ?? sameName.last)?.path
        }
        listedFiles.reserveCapacity(files.count)
        for file in files {
            if let known = ListedFile(file.entry, path: file.path, otherName: file.otherName) {
                listedFiles.append(known)
            } else {
                unreadableFiles.append(file.path)
            }
        }
        let listedKeys = Set(listedFiles.map(\.path.canonicalKey))
        let mayReturn = items.filter {
            $0.isMissing && $0.isAnnotated && $0.contentFingerprint != nil
                && listedKeys.contains($0.path.canonicalKey)
        }
        return Comparison(
            items: items,
            itemsByPath: itemsByPath,
            subfolders: subfolders,
            missingIDsWithTwins: mayReturn.isEmpty
                ? [] : try store.itemIDsWithTwins(among: mayReturn.map(\.id), includingCopies: false),
            listedFolders: Self.listedEntries(entries, of: .directory, in: folder) {
                subfolders[$0]?.path
            },
            listedFiles: listedFiles,
            unreadableFiles: unreadableFiles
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
        let fileKeys = comparison.fileKeys
        var changedFolders = 0
        for (key, folder) in pairedFolders where !folderKeys.contains(key) {
            // This leaves the state of a known folder as it is.
            _ = try currentWriter(for: run).upsertFolder(
                volumeID: folder.volumeID,
                parentID: folder.parentID,
                path: folder.path,
                foundBy: .other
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
