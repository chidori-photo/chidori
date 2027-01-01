import ChidoriDomain

/// Runs connection checks (decision 0016). `ConnectionCheck` decides, and this reads.
///
/// An actor of its own, because it keeps the state of the random numbers.
actor ConnectionChecker {
    /// Nil without an open catalog. Then there is no random file to read.
    private let store: (any ConnectionCheckCatalog)?
    private let connection: any VolumeConnection
    private var random: SplitMix64

    /// - Parameter randomSeed: Decides which files are read.
    init(store: (any ConnectionCheckCatalog)?, connection: any VolumeConnection, randomSeed: UInt64) {
        self.store = store
        self.connection = connection
        random = SplitMix64(seed: randomSeed)
    }

    /// Runs a check to its end. A call that takes longer than the time limit counts as
    /// no answer.
    /// - Throws: What the catalog throws, or `CancellationError`.
    func run(
        _ check: ConnectionCheck, on volume: Volume, using reader: NASReader
    ) async throws -> ConnectionCheck.Verdict {
        let connection = self.connection
        var check = check
        while true {
            switch check.step {
            case .findMount:
                check.foundMount(try await answer(from: reader) { connection.currentMount(of: volume) } ?? nil)
            case .chooseFile(let files):
                check.chose(files.randomElement(using: &random))
            case .chooseFromCatalog(let gone):
                check.chose(try chooseFile(for: check, after: gone))
            case .read(let file):
                let path = VolumeMountPath.absolutePath(mountPath: check.mount.path, relative: file)
                check.read(file, try await answer(from: reader) { connection.readFirstBytes(atPath: path) } ?? .failed)
            case .ended(let verdict):
                return verdict
            }
        }
    }

    /// Returns nil if the time limit passed.
    private func answer<Value: Sendable>(
        from reader: NASReader, _ work: @escaping @Sendable () -> Value
    ) async throws -> Value? {
        do {
            return try await reader.read(work)
        } catch NASReadError.timedOut {
            return nil
        }
    }

    private func chooseFile(for check: ConnectionCheck, after gone: RelativePath?) throws -> RelativePath? {
        guard let store else {
            return nil
        }
        for search in check.searches(afterGoneFileIn: try gone.map { try folders(above: $0, in: store) } ?? []) {
            if let file = try store.randomPresentItemPath(
                using: &random, outside: search.outside, notDirectlyIn: search.notDirectlyIn
            ) {
                return file
            }
        }
        return nil
    }

    /// The folders that a file is in, from the outermost to the deepest, without the root folder.
    private func folders(above file: RelativePath, in store: any ConnectionCheckCatalog) throws -> [Folder] {
        var folders: [Folder] = []
        var next = try store.rootFolder()?.id
        while let id = next {
            let folder = try store.childFolders(parentID: id).first { file.isInside($0.path) }
            folder.map { folders.append($0) }
            next = folder?.id
        }
        return folders
    }
}
