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

    /// Finds the volume and notes how it is mounted now, for later checks in the
    /// same run.
    func connect(to volume: Volume, rootID: Int64) async throws -> RunConnection {
        let connection = self.connection
        let mount: VolumeMount?
        do {
            mount = try await reader.read { connection.currentMount(of: volume) }
        } catch NASReadError.timedOut {
            throw IndexingError.volumeDisconnected(folderID: rootID)
        }
        guard let mount, VolumeMountPath.isUsable(mount.path) else {
            throw IndexingError.volumeUnavailable
        }
        return RunConnection(volume: volume, mount: mount)
    }

    /// Throws `IndexingError.volumeDisconnected` unless the volume is still
    /// connected, which means that an error belongs to `folder` or a file in it.
    func requireConnection(_ run: RunConnection, after folder: Folder) async throws {
        do {
            guard try await isConnected(run, after: folder) else {
                throw IndexingError.volumeDisconnected(folderID: folder.id)
            }
        } catch NASReadError.timedOut {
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
        let connection = self.connection
        let mount = try await reader.read { connection.currentMount(of: run.volume) }
        guard mount == run.mount else {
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
                    near: checkFileGenerator.nextRandomKey(),
                    outside: [sharedFolder],
                    notDirectlyIn: nil
                )
            }
            guard let path = try file ?? store.presentItemPath(
                near: checkFileGenerator.nextRandomKey(),
                outside: excluded.map { [$0] } ?? [],
                notDirectlyIn: nil
            ) else {
                return attempt == 0
            }
            let absolutePath = Self.absolutePath(mountPath: run.mount.path, relative: path)
            switch try await reader.read({ connection.readFirstBytes(atPath: absolutePath) }) {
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
