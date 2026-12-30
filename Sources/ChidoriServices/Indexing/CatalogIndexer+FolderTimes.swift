import ChidoriDomain

/// Asking folders for their modification times, so that a check lists only those that changed and a part of
/// the others (decision 0017, section 4, "Changed folders"; issue #638).
extension CatalogIndexer {
    private struct TimeReading: Sendable {
        let answer: FolderLook.Answer
        let askedAt: Int64
        /// Whether nobody answered in time. Otherwise each of thousands of folders would wait that long.
        var needsConnectionCheck = false
    }

    /// Asks those of the folders that this check hasn't asked yet, many at once.
    ///
    /// A wrong answer is never harmful: whatever a folder says, only listing it and looking up what is gone
    /// decide what is missing. During an outage, macOS can also say that no folder is there. Then the first
    /// listing finds that out, as for any other error.
    func askForTimes(
        of folders: [Folder], connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws {
        let toAsk = folders.filter { !rescan.folderLook.hasAsked($0.id) }
        guard !toAsk.isEmpty else { return }
        var askedCount = folders.count - toAsk.count
        reportCheck(.folderTimes(asked: askedCount, found: folders.count), run: run)
        try await readTimes(of: toAsk, connection: connection, run: run) { folder, reading in
            rescan.folderLook.note(
                reading.answer, of: folder, askedAt: reading.askedAt,
                isDone: rescan.isDone(with: folder, at: reading.askedAt)
            )
            askedCount += 1
            // The details look at it once a second.
            if askedCount.isMultiple(of: 32) || askedCount == folders.count {
                reportCheck(.folderTimes(asked: askedCount, found: folders.count), run: run)
            }
        }
    }

    /// Asks these folders once more, and tells for each whether it still says its stored time.
    func askAgain(
        _ folders: [Folder], connection: RunConnection, run: RunToken,
        use: (Folder, _ isUnchanged: Bool) async throws -> Void
    ) async throws {
        try await readTimes(of: folders, connection: connection, run: run) { folder, reading in
            try await use(folder, folder.listedModifiedAt.map { reading.answer == .time($0) } ?? false)
        }
    }

    private func readTimes(
        of folders: [Folder], connection: RunConnection, run: RunToken,
        use: (Folder, TimeReading) async throws -> Void
    ) async throws {
        var next = folders.makeIterator()
        let (fileSystem, clock, reader) = (fileSystem, clock, reader)
        let mountPath = connection.mount.path
        try await readTogether(
            atMost: { reader.maxFolderTimesOfACheck }, connection: connection, run: run
        ) { _ in
            next.next().map { .read($0) }
        } read: { folder in
            let path = Self.absolutePath(mountPath: mountPath, relative: folder.path)
            let started = clock.nowMilliseconds()
            do {
                // Before the question, on its own thread: a change after it gives the folder a later time.
                return try await reader.read {
                    let askedAt = clock.nowMilliseconds()
                    let time = try fileSystem.folderModificationTime(atPath: path)
                    return TimeReading(answer: time.map { .time($0) } ?? .unknown, askedAt: askedAt)
                }
            } catch FileSystemError.unavailable {
                throw IndexingError.volumeDisconnected(folderID: folder.id)
            } catch NASReadError.timedOut, FileSystemError.timedOut {
                return TimeReading(answer: .failed, askedAt: started, needsConnectionCheck: true)
            } catch is FileSystemError {
                return TimeReading(answer: .failed, askedAt: started)
            }
        } folderInDoubt: { folder, reading in
            reading.needsConnectionCheck ? folder : nil
        } use: { folder, reading in
            try await use(folder, reading)
        }
    }

    /// Has the next check of all folders list this one, whatever its time says, because something in it isn't
    /// as the catalog knows it.
    func listAgain(_ folderID: Int64, using writer: any CatalogWriter) throws {
        guard let folder = try store.folder(id: folderID), folder.listedModifiedAt != nil,
              let checkedAt = folder.lastCheckedAt else { return }
        _ = try writer.recordFolderCheck(folderID: folderID, checkedAt: checkedAt, listedModifiedAt: nil)
    }
}
