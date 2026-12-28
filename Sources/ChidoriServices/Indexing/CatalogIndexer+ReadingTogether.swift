import ChidoriDomain

/// Reading several files at once. Index jobs and checks share this one way, so that the order,
/// the connection checks and Stop work the same for both.
extension CatalogIndexer {
    /// A file to read, and what its caller has to know once it was read.
    struct FileToRead<Context: Sendable>: Sendable {
        let listed: ListedFile
        let folder: Folder
        let readsMedia: Bool
        let readsFingerprint: Bool
        var ffprobe = FFprobeUse.required
        let context: Context
    }

    /// What comes next in the order in which the results are used.
    enum NextRead<File: Sendable, Reading: Sendable> {
        case read(File)
        /// Nothing has to be read from the NAS for this one.
        case known(File, Reading)
    }

    /// How far reads run ahead: at most this many times `maxReads` were started and not used yet.
    ///
    /// Whatever ends a check throws those away, although each counted towards the hashing limit.
    /// While one read takes long, the others go on until then. With 8 at once, that is about
    /// 1.5 seconds at the measured speed (docs/benchmarks/fingerprint-reads.md).
    private static var readsAheadFactor: Int { 8 }

    /// How a read ended, in the task that belongs to it.
    private struct FinishedRead<File: Sendable, Reading: Sendable>: Sendable {
        let index: Int
        let file: File
        let result: Result<Reading, any Error>
        let endedAt: ContinuousClock.Instant
    }

    func folder(of item: MediaItem) throws -> Folder {
        guard let folder = try store.folder(id: item.folderID) else {
            throw CatalogError.folderNotFound(item.folderID)
        }
        return folder
    }

    /// Reads the details or fingerprints of files, several at once (`readTogether`).
    func readFiles<Context: Sendable>(
        atMost maxReads: () -> Int,
        connection: RunConnection,
        run: RunToken,
        next: (_ unusedCount: Int) async throws -> FileToRead<Context>?,
        use: (FileToRead<Context>, FileReading) async throws -> Void
    ) async throws {
        let (decoder, contentHasher, reader) = (decoder, contentHasher, reader)
        let mountPath = connection.mount.path
        try await readTogether(atMost: maxReads, connection: connection, run: run) { unusedCount in
            try await next(unusedCount).map { file in
                file.readsMedia || file.readsFingerprint ? .read(file) : .known(file, FileReading())
            }
        } read: { file in
            try await Self.read(
                file.listed,
                atPath: Self.absolutePath(mountPath: mountPath, relative: file.listed.path),
                in: file.folder,
                readsMedia: file.readsMedia,
                readsFingerprint: file.readsFingerprint,
                ffprobe: file.ffprobe,
                decoder: decoder,
                contentHasher: contentHasher,
                reader: reader
            )
        } folderInDoubt: { file, reading in
            reading.needsConnectionCheck ? file.folder : nil
        } use: { file, reading in
            if reading.showsThatNASAnswers(file.listed) {
                connection.readFiles.add(file.listed.path)
            }
            try await use(file, reading)
        }
    }

    /// Reads from the NAS, several files at once, and hands each result to `use` in the order of
    /// `next`. So what is decided and saved doesn't depend on which read was fastest.
    ///
    /// Reads don't run far ahead of what was used (`readsAheadFactor`).
    ///
    /// After a failure, such as an outage, no new read starts. The files before it are still used,
    /// and then it is thrown. Being canceled, losing the token or a failed connection check ends
    /// all reads at once.
    ///
    /// - Parameters:
    ///   - maxReads: How many reads may be in progress. Asked before each one. A read of `use` is one
    ///     of them, because the next one starts only afterwards.
    ///   - next: The next file, or nil if none may start now. This ends once there is none and all
    ///     were used. `unusedCount` is how many came before that weren't used yet.
    ///   - read: Runs in a task of its own.
    ///   - folderInDoubt: The folder of the file, if its read failed in a way that also fails when
    ///     the NAS is gone. Then the connection is checked before anything else happens.
    ///   - isCheckedByUse: Whether a read failed in such a way, but `use` checks the connection,
    ///     because only that knows which files may be read for it. No new read starts before.
    func readTogether<File: Sendable, Reading: Sendable>(
        atMost maxReads: () -> Int,
        connection: RunConnection,
        run: RunToken,
        next: (_ unusedCount: Int) async throws -> NextRead<File, Reading>?,
        read: @escaping @Sendable (File) async throws -> Reading,
        folderInDoubt: (File, Reading) -> Folder?,
        isCheckedByUse: (File, Reading) -> Bool = { _, _ in false },
        use: (File, Reading) async throws -> Void
    ) async throws {
        // Reads end in any order. This keeps those that ended before an earlier one was used.
        var finished: [Int: (file: File, result: Result<Reading, any Error>, wasRead: Bool)] = [:]
        var startedCount = 0
        var usedCount = 0
        // The reads among those that were started and not used yet. What was known before
        // costs nothing, so it doesn't count.
        var unusedReadCount = 0
        // How many have to be used before another read may start.
        var usedCountToGoOn = 0
        var runningCount = 0
        var hasFailed = false
        // When the last connection check started.
        var checkedAt: ContinuousClock.Instant?
        // Throwing out of the group cancels the reads still in progress, and
        // canceled reads return at once.
        try await withThrowingTaskGroup(of: FinishedRead<File, Reading>.self) { group in
            while true {
                // Stop, or a newer run that has taken over, during the last read or use.
                try checkCanContinue(run)
                while let (file, result, wasRead) = finished.removeValue(forKey: usedCount) {
                    usedCount += 1
                    if wasRead { unusedReadCount -= 1 }
                    try await use(file, result.get())
                }
                let mostReads = maxReads()
                if !hasFailed, runningCount < mostReads, unusedReadCount < Self.readsAheadFactor * mostReads,
                   usedCount >= usedCountToGoOn, let step = try await next(startedCount - usedCount) {
                    let index = startedCount
                    startedCount += 1
                    switch step {
                    case .known(let file, let reading):
                        finished[index] = (file, .success(reading), wasRead: false)
                    case .read(let file):
                        runningCount += 1
                        unusedReadCount += 1
                        // The task returns a failure instead of throwing it, so that
                        // the files before it can still be used.
                        group.addTask {
                            let result: Result<Reading, any Error>
                            do {
                                result = .success(try await read(file))
                            } catch {
                                result = .failure(error)
                            }
                            return FinishedRead(index: index, file: file, result: result, endedAt: .now)
                        }
                    }
                    continue
                }
                guard let read = try await group.next() else {
                    return
                }
                runningCount -= 1
                // Before anything else, so that a check that was stopped or replaced doesn't end as
                // one that lost the NAS.
                try checkCanContinue(run)
                switch read.result {
                case .success(let reading):
                    // Start nothing new until the NAS is known to answer. One
                    // check covers every read that ended before it started.
                    if let folder = folderInDoubt(read.file, reading), checkedAt.map({ read.endedAt >= $0 }) ?? true {
                        checkedAt = .now
                        try await requireConnection(connection, after: folder)
                    }
                    if isCheckedByUse(read.file, reading) {
                        usedCountToGoOn = max(usedCountToGoOn, read.index + 1)
                    }
                case .failure:
                    hasFailed = true
                }
                finished[read.index] = (read.file, read.result, wasRead: true)
            }
        }
    }
}
