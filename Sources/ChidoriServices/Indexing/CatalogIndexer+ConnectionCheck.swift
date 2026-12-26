import ChidoriDomain

/// The connection check of decision 0016, which tells a disconnected NAS from a
/// bad file or folder.
extension CatalogIndexer {
    /// How one run or rescan reached the volume when it started.
    struct RunConnection: Sendable {
        let volume: Volume
        let mount: VolumeMount
        /// A file this run has already read.
        var readFile: RelativePath?

        func withReadFile(_ file: RelativePath?) -> RunConnection {
            RunConnection(volume: volume, mount: mount, readFile: file)
        }
    }

    /// Finds the volume and notes how it is mounted now, for later checks in the
    /// same run.
    func connect(to volume: Volume, rootID: Int64) async throws -> RunConnection {
        try await Self.connect(to: volume, for: rootID, connection: connection, reader: reader)
    }

    /// The same for `ListSubfolders`, which has a reader of its own. An error
    /// names the folder `folderID`.
    static func connect(
        to volume: Volume,
        for folderID: Int64,
        connection: any VolumeConnection,
        reader: NASReader
    ) async throws -> RunConnection {
        let mount: VolumeMount?
        do {
            mount = try await reader.read { connection.currentMount(of: volume) }
        } catch NASReadError.timedOut {
            throw IndexingError.volumeDisconnected(folderID: folderID)
        }
        guard let mount, VolumeMountPath.isUsable(mount.path) else {
            throw IndexingError.volumeUnavailable
        }
        return RunConnection(volume: volume, mount: mount)
    }

    /// Whether the NAS answers: the connection check without any file or folder in doubt.
    ///
    /// It has a thread of its own. However often it is repeated during a stall, only one read
    /// is left behind, and the others wait for that one until their time limit.
    public func isConnected() async -> Bool {
        do {
            guard let root = try store.rootFolder(), let folder = try store.folder(id: root.id),
                  let volume = try store.volume(id: root.volumeID) else {
                return false
            }
            let run = try await Self.connect(
                to: volume, for: root.id, connection: connection, reader: repeatedCheckReader)
            _ = try await checkConnection(run, after: folder, absence: Absence(), using: repeatedCheckReader)
            return true
        } catch {
            return false
        }
    }

    /// What a listing no longer shows, and what it still does. A connection
    /// check must not read a file that may be gone.
    struct Absence: Sendable {
        var items: [MediaItem] = []
        var folders: [Folder] = []
        /// Files in the same folder that are still listed and can be read.
        var readableFiles: [RelativePath] = []

        var isEmpty: Bool { items.isEmpty && folders.isEmpty }

        func includes(_ file: RelativePath) -> Bool {
            items.contains { $0.path.canonicalKey == file.canonicalKey }
                || folders.contains { file.isInside($0.path) }
        }
    }

    /// Throws `IndexingError.volumeDisconnected` unless the volume is still
    /// connected, which means that an error belongs to `folder` or a file in it.
    ///
    /// Returns the file whose reading proved it. Nil means that there was no
    /// file to read, because nothing suitable has been indexed yet. Then only
    /// the mount was checked, which isn't enough to mark anything missing.
    /// - Parameter absence: What may be gone. Without it, that is all of `folder`.
    @discardableResult
    func requireConnection(
        _ run: RunConnection,
        after folder: Folder,
        absence: Absence? = nil
    ) async throws -> RelativePath? {
        do {
            return try await checkConnection(
                run,
                after: folder,
                // A file inside the root folder does as well: if it can be
                // read, the NAS answers.
                absence: absence ?? Absence(folders: folder.isRoot ? [] : [folder]),
                using: reader
            )
        } catch NASReadError.timedOut {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        }
    }

    /// The volume counts as connected if it still has the same mount and a
    /// known file outside `absence` can be read.
    ///
    /// A file that is gone proves nothing, so up to three are tried. The gone
    /// file and `folder` may both be in a folder that was renamed, so the next
    /// one is taken from outside the folder they share, if there is one.
    private func checkConnection(
        _ run: RunConnection,
        after folder: Folder,
        absence: Absence,
        using reader: NASReader
    ) async throws -> RelativePath? {
        let connection = self.connection
        let disconnected = IndexingError.volumeDisconnected(folderID: folder.id)
        let mount = try await reader.read { connection.currentMount(of: run.volume) }
        guard mount == run.mount else {
            throw disconnected
        }
        let excluded = absence.folders.map(\.id)
        // Any present item directly in the folder is either listed, and then in
        // `readableFiles`, or absent.
        let excludedFolderID = absence.items.isEmpty ? nil : folder.id
        var file = run.readFile.flatMap { absence.includes($0) ? nil : $0 }
            ?? absence.readableFiles.randomElement(using: &checkFileGenerator)
        var sharedFolderID: Int64?
        for attempt in 0..<3 {
            if file == nil, let sharedFolderID {
                file = try store.randomPresentItemPath(
                    using: &checkFileGenerator,
                    outside: excluded + [sharedFolderID],
                    notDirectlyIn: excludedFolderID
                )
            }
            guard let path = try file ?? store.randomPresentItemPath(
                using: &checkFileGenerator,
                outside: excluded,
                notDirectlyIn: excludedFolderID
            ) else {
                guard attempt == 0 else {
                    throw disconnected
                }
                return nil
            }
            let absolutePath = Self.absolutePath(mountPath: run.mount.path, relative: path)
            switch try await reader.read({ connection.readFirstBytes(atPath: absolutePath) }) {
            case .succeeded:
                return path
            case .failed:
                throw disconnected
            case .gone:
                file = nil
                sharedFolderID = try idOfFolder(containing: path, and: folder)
            }
        }
        throw disconnected
    }

    /// Returns the deepest folder that contains both `path` and `folder`, or nil
    /// if that is the root folder. Everything is inside that one, so looking
    /// outside it would go through the whole catalog and find nothing.
    ///
    /// Every folder above `folder` is in the catalog, so there always is an ID.
    private func idOfFolder(containing path: RelativePath, and folder: Folder) throws -> Int64? {
        var next = folder.parentID
        while let id = next, let ancestor = try store.folder(id: id), !ancestor.isRoot {
            if path.isInside(ancestor.path) {
                return ancestor.id
            }
            next = ancestor.parentID
        }
        return nil
    }
}
