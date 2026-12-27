import ChidoriDomain

/// When index jobs and rescans run the connection check of decision 0016
/// (`ConnectionCheck`), and with which files.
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
    public func nasAnswers() async -> Bool {
        do {
            guard let root = try store.rootFolder(), let volume = try store.volume(id: root.volumeID) else {
                return false
            }
            let run = try await Self.connect(
                to: volume, for: root.id, connection: connection, reader: repeatedCheckReader)
            let verdict = try await connectionChecker.run(
                ConnectionCheck(mount: run.mount), on: volume, using: repeatedCheckReader)
            return verdict != .disconnected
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
        // A file inside the root folder does as well: if it can be read, the NAS answers.
        let absence = absence ?? Absence(folders: folder.isRoot ? [] : [folder])
        let check = ConnectionCheck(
            mount: run.mount,
            folderInDoubt: folder,
            search: ConnectionCheck.Search(
                outside: absence.folders.map(\.id),
                // Any present item directly in the folder is either listed, and then in
                // `readableFiles`, or absent.
                notDirectlyIn: absence.items.isEmpty ? nil : folder.id
            ),
            knownFile: run.readFile.flatMap { absence.includes($0) ? nil : $0 },
            listedFiles: absence.readableFiles
        )
        switch try await connectionChecker.run(check, on: run.volume, using: reader) {
        case .answers(let file): return file
        case .onlyMounted: return nil
        case .disconnected: throw IndexingError.volumeDisconnected(folderID: folder.id)
        }
    }
}
