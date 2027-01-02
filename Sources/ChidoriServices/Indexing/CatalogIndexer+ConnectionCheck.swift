import ChidoriDomain
import Foundation

/// When index jobs and rescans run the connection check of decision 0016
/// (`ConnectionCheck`), and with which files.
extension CatalogIndexer {
    /// How one run or rescan reached the volume when it started.
    struct RunConnection: Sendable {
        let volume: Volume
        let mount: VolumeMount
        /// The files this run has read. All copies of this value share them, so that a check
        /// anywhere in the run knows them.
        let readFiles = ReadFilesStore()
    }

    /// `ReadFiles` that many can use at once. `@unchecked Sendable` tells the compiler that
    /// the lock protects them.
    final class ReadFilesStore: @unchecked Sendable {
        private let lock = NSLock()
        private var files = ReadFiles()

        func add(_ file: RelativePath) {
            lock.withLock { files.add(file) }
        }

        func file(unless isInDoubt: (RelativePath) -> Bool) -> RelativePath? {
            lock.withLock { files }.file(unless: isInDoubt)
        }
    }

    /// How the root folder's volume is mounted now, or nil if it isn't or if nothing says so in
    /// time. A different answer than before means that the volume was gone in between.
    public func currentMount() async -> VolumeMount? {
        guard let root = try? store.rootFolder(), let volume = try? store.volume(id: root.volumeID) else {
            return nil
        }
        return try? await connect(to: volume, rootID: root.id).mount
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

    /// Throws `IndexingError.volumeDisconnected` if the volume was unmounted since the run began, also if it
    /// is back. It reads nothing from the NAS, so it doesn't notice one that doesn't answer (`requireConnection`).
    func requireMount(_ run: RunConnection, folderID: Int64) async throws {
        let (port, volume) = (connection, run.volume)
        let mount: VolumeMount?
        do {
            mount = try await reader.read { port.currentMount(of: volume) }
        } catch NASReadError.timedOut {
            mount = nil
        }
        guard mount == run.mount else { throw IndexingError.volumeDisconnected(folderID: folderID) }
    }

    /// Runs `work`, and forgets what matching has looked up if that loses the volume. Nobody knows what
    /// happens on the NAS until it is back.
    func noticingLostVolume<Result>(_ work: () async throws -> Result) async throws -> Result {
        do {
            return try await work()
        } catch {
            switch error {
            case IndexingError.volumeDisconnected, IndexingError.volumeUnavailable: rememberedLookups.forget()
            default: break
            }
            throw error
        }
    }

    /// What the connection check without any file or folder in doubt finds.
    ///
    /// It has a thread of its own. However often it is repeated during a stall, only one read
    /// is left behind, and the others wait for that one until their time limit.
    public func checkNAS() async -> NASAnswer {
        do {
            guard let root = try store.rootFolder(), let volume = try store.volume(id: root.volumeID) else {
                return .notMounted
            }
            let run = try await Self.connect(
                to: volume, for: root.id, connection: connection, reader: repeatedCheckReader)
            let verdict = try await connectionChecker.run(
                ConnectionCheck(mount: run.mount), on: volume, using: repeatedCheckReader)
            return verdict == .disconnected ? .silent : .answers
        } catch IndexingError.volumeUnavailable {
            return .notMounted
        } catch {
            return .silent
        }
    }

    /// What `checkNAS` finds.
    public enum NASAnswer: Equatable, Sendable {
        case answers
        /// The volume is mounted, but the NAS doesn't answer.
        case silent
        case notMounted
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
    /// Returns whether reading a file proved it. If not, there was no file to
    /// read, because nothing suitable has been indexed yet. Then only the mount
    /// was checked, which isn't enough to mark anything missing.
    /// - Parameter absence: What may be gone. Without it, that is all of `folder`.
    @discardableResult
    func requireConnection(
        _ run: RunConnection,
        after folder: Folder,
        absence: Absence? = nil
    ) async throws -> Bool {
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
            knownFile: run.readFiles.file(unless: absence.includes),
            listedFiles: absence.readableFiles
        )
        switch try await connectionChecker.run(check, on: run.volume, using: reader) {
        case .answers(let file):
            // Of all files, this one is the best for the next check.
            run.readFiles.add(file)
            return true
        case .onlyMounted: return false
        case .disconnected: throw IndexingError.volumeDisconnected(folderID: folder.id)
        }
    }
}
