import ChidoriDomain

/// The connection check of decision 0016, which tells a disconnected NAS from a
/// bad file or folder.
extension CatalogIndexer {
    /// How one run or rescan reached the volume when it started.
    struct RunConnection: Sendable {
        let volume: Volume
        let mount: VolumeMount
        /// A file this run has already read, from a folder it has finished.
        var readFile: RelativePath?
    }

    /// Notes how the volume is mounted now, for later checks in the same run.
    func connect(
        to volume: Volume,
        mountPath: String,
        rootID: Int64
    ) async throws -> RunConnection {
        guard let mount = try await connection.currentMount(of: volume),
              mount.path == mountPath else {
            throw IndexingError.volumeDisconnected(folderID: rootID)
        }
        return RunConnection(volume: volume, mount: mount)
    }

    /// Throws `IndexingError.volumeDisconnected` unless the volume is still
    /// connected, which means that an error belongs to `folder` or a file in it.
    func requireConnection(_ run: RunConnection, after folder: Folder) async throws {
        guard try await isConnected(run, after: folder) else {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        }
    }

    /// The volume counts as connected if it still has the same mount and a
    /// known file outside `folder` can be read.
    ///
    /// A file that is gone proves nothing, so up to three are tried. The gone
    /// file and `folder` may both be in a folder that was renamed, so the next
    /// one is taken from outside the folder they share, if there is one.
    /// Without any file to try, only the mount counts: nothing has been indexed
    /// yet.
    private func isConnected(_ run: RunConnection, after folder: Folder) async throws -> Bool {
        guard try await connection.currentMount(of: run.volume) == run.mount else {
            return false
        }
        // Nothing is outside the root folder. A file inside it does as well:
        // if it can be read, the NAS answers.
        let excluded = folder.isRoot ? nil : folder.path
        var file = run.readFile
        if let excluded, file?.isInside(excluded) == true {
            file = nil
        }
        var sharedFolder: RelativePath?
        for attempt in 0..<3 {
            if file == nil, let sharedFolder {
                file = try store.presentItemPath(
                    near: randomGenerator.nextRandomKey(),
                    outside: sharedFolder
                )
            }
            guard let path = try file ?? store.presentItemPath(
                near: randomGenerator.nextRandomKey(),
                outside: excluded
            ) else {
                return attempt == 0
            }
            let result = try await connection.readFirstBytes(
                atPath: Self.absolutePath(mountPath: run.mount.path, relative: path)
            )
            switch result {
            case .succeeded:
                return true
            case .failed:
                return false
            case .gone:
                file = nil
                sharedFolder = path.commonFolder(with: folder.path)
                // Everything is inside the root folder.
                if try sharedFolder?.canonicalKey == store.rootFolder()?.path.canonicalKey {
                    sharedFolder = nil
                }
            }
        }
        return false
    }
}
