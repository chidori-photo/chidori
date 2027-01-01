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
                    reading.media = .photo(try await reader.read {
                        try decoder.photoMetadata(atPath: absolutePath)
                    })
                case .video where ffprobe == .isMissing:
                    reading.media = .unsupported
                    reading.lacksFFprobe = true
                case .video:
                    // `reader` stops waiting for a read, but can't end it. This ends
                    // the video's process, however the wait ended.
                    let cancellation = ReadCancellation()
                    defer { cancellation.cancel() }
                    do {
                        reading.media = .video(try await reader.read {
                            try decoder.videoMetadata(atPath: absolutePath, cancellation: cancellation)
                        })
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
                reading.fingerprintFailure = switch error {
                case ContentHashingError.notFound: nil
                case ContentHashingError.permissionDenied: .permissionDenied
                case NASReadError.timedOut: .timedOut
                default: .unreadable
                }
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

    /// Forgets the pictures of an item before it stands for another photo (`forgetPictures`), and has the
    /// window do the same once it hears of `changes`.
    func forgetPictures(of item: MediaItem, in changes: inout FoundChanges) async {
        changes.itemIDsWithNewPictures.insert(item.id)
        await forgetPictures(item)
    }

    /// Call it once everything else of a check is done and saved. Throws
    /// `IndexingError.imageDecoderUnavailable` if videos wait for ffprobe.
    func requireFFprobe(for rescan: ScheduledRescan) throws {
        if rescan.lacksFFprobe {
            throw IndexingError.imageDecoderUnavailable
        }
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
        /// The missing items with a listed name that have a twin or a copy (`MoveMatchingCatalog.itemIDsWithTwins`).
        let missingIDsWithTwins: Set<Int64>
        // Both are sorted by name, so results don't depend on the order in
        // which the filesystem adapter lists them.
        let listedFolders: [ListedEntry]
        let listedFiles: [ListedFile]
        /// Files that are listed without their size or modification time. They are
        /// there, so their items stay as they are, and new ones wait for a listing
        /// that says both. The caller checks the connection, as after any failed read.
        let unreadableFiles: [RelativePath]
        /// The folders directly in it that are gone, and the new ones that each of them can be now. Nil if none
        /// can have got another name, or if nobody waits for that anymore (`noteListing`).
        fileprivate(set) var possibleNewNames: PossibleNewNames?

        /// The canonical paths of all files in the listing.
        var fileKeys: Set<String> {
            Set((listedFiles.map(\.path) + unreadableFiles).map(\.canonicalKey))
        }

        /// What happens to one of `listedFiles`.
        func decision(about file: ListedFile) -> FileDecision {
            FileDecision(
                about: file, among: itemsByPath[file.path.canonicalKey] ?? [], missingIDsWithTwins: missingIDsWithTwins
            )
        }

        private var folderKeys: Set<String> { Set(listedFolders.map(\.path.canonicalKey)) }

        func shows(_ folder: Folder) -> Bool {
            listedFolders.contains { $0.path.canonicalKey == folder.path.canonicalKey }
        }

        /// The folders that the catalog has as present, but the listing doesn't show.
        var absentFolders: [Folder] {
            let folderKeys = folderKeys
            return subfolders.values
                .filter { !$0.isMissing && !folderKeys.contains($0.path.canonicalKey) }
                .sorted { $0.id < $1.id }
        }

        /// The folders that the catalog has neither as present nor as missing. One that is there in two spellings
        /// is left out, because nobody knows which one is meant.
        var unknownFolders: [ListedEntry] {
            listedFolders.filter { $0.otherName == nil && subfolders[$0.path.canonicalKey] == nil }
        }

        /// What the catalog has as present, but the listing doesn't show.
        var absence: Absence {
            let fileKeys = fileKeys
            var absence = Absence()
            absence.folders = absentFolders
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

    /// Lists a folder and compares that with the catalog. Every listing by an index job or a check goes through
    /// this, so that what was compared in the folder to find new names is never kept by mistake (`noteListing`).
    ///
    /// - Parameter looksForNewNames: False if all new folders in it are added now and all that are gone go missing.
    func listAndCompare(
        _ folder: Folder, looksForNewNames: Bool, connection: RunConnection, run: RunToken
    ) async throws -> Comparison {
        let entries = try await listEntries(of: folder, mountPath: connection.mount.path)
        // A newer run may know more by now.
        try checkCanContinue(run)
        var comparison = try compare(entries, with: folder)
        comparison.possibleNewNames = noteListing(
            of: folder.id, gone: comparison.absentFolders, new: looksForNewNames ? comparison.unknownFolders : [])
        return comparison
    }

    /// What the usual rules say about one file that was looked at without listing its folder.
    func decision(about entry: FileEntry, in folder: Folder) throws -> (file: ListedFile, decision: FileDecision)? {
        let comparison = try compare([entry], with: folder)
        return comparison.listedFiles.first.map { ($0, comparison.decision(about: $0)) }
    }

    /// Private, so that nobody compares a listing without `listAndCompare`.
    private func compare(_ entries: [FileEntry], with folder: Folder) throws -> Comparison {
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
            // Copies too: another photo can be in this place since before the user gave the item anything, and
            // nobody has looked since (#1080).
            missingIDsWithTwins: mayReturn.isEmpty
                ? [] : try store.itemIDsWithTwins(among: mayReturn.map(\.id), includingCopies: true),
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

    /// Saves the listed subfolders, except those for which `finder` returns nil. New ones are added,
    /// known ones take over a new spelling, and missing ones come back. Second names that aren't
    /// listed anymore are forgotten.
    ///
    /// `use` gets each folder right after it was saved, and what was known of it before.
    /// Returns how many other folders lost their second name.
    func saveSubfolders(
        in comparison: Comparison, of folder: Folder, run: RunToken,
        foundBy finder: (ListedEntry, _ known: Folder?) -> FolderFinder?,
        use: (_ saved: Folder, _ known: Folder?) -> Void
    ) throws -> Int {
        try save(comparison.listedFolders, in: comparison, of: folder, run: run, foundBy: finder, use: use)
        return try forgetSecondNames(notIn: comparison, run: run)
    }

    /// The same for some of the listed subfolders, without forgetting second names.
    func save(
        _ listedFolders: [ListedEntry], in comparison: Comparison, of folder: Folder, run: RunToken,
        foundBy finder: (ListedEntry, _ known: Folder?) -> FolderFinder?,
        use: (_ saved: Folder, _ known: Folder?) -> Void
    ) throws {
        for listed in listedFolders {
            try Task.checkCancellation()
            let known = comparison.subfolders[listed.path.canonicalKey]
            if let finder = finder(listed, known) {
                use(try currentWriter(for: run).upsertFolder(
                    volumeID: folder.volumeID, parentID: folder.id, path: listed.path, otherName: listed.otherName,
                    foundBy: finder
                ), known)
            }
        }
    }

    /// Forgets the second names of folders and files that the listing no longer
    /// shows at all. Those it still shows are saved with their current names.
    ///
    /// Missing folders are left out, because saving a folder's names also brings
    /// it back.
    /// Returns how many folders changed.
    private func forgetSecondNames(notIn comparison: Comparison, run: RunToken) throws -> Int {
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
        try save(drafts, using: currentWriter(for: run))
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

extension ListedFile {
    /// Nil if the NAS didn't say how large the file is or when it was changed.
    /// Then nobody can tell whether it is still the same one, so it counts as a
    /// file that couldn't be read, and never as another one (decision 0017).
    init?(_ entry: FileEntry, path: RelativePath, otherName: String?) {
        guard let fileSize = entry.fileSize, fileSize >= 0, let modifiedAt = entry.modifiedAt else {
            return nil
        }
        self.init(path: path, otherName: otherName, fileSize: fileSize, modifiedAt: modifiedAt)
    }
}
