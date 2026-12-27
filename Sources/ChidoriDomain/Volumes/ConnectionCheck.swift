/// The rules of the connection check, which tells a disconnected NAS from a bad file or
/// folder (decision 0016): what to look at next, and what the answers mean.
///
/// It reads nothing itself. Whoever runs it does what `step` says and reports the result
/// with the matching function, until `step` is `.ended`.
///
/// The volume is connected if it still has the same mount and a known file can be read. A
/// file that is gone proves nothing, so up to three are tried.
public struct ConnectionCheck: Sendable {
    public enum Verdict: Equatable, Sendable {
        /// The NAS sent a part of this file.
        case answers(RelativePath)
        /// The volume still has its mount, and there was no file to read. That isn't enough
        /// to mark anything missing.
        case onlyMounted
        case disconnected
    }

    public enum Step: Equatable, Sendable {
        /// Find out how the volume is mounted now, for `foundMount`.
        case findMount
        /// Choose one of these at random, for `chose`.
        case chooseFile([RelativePath])
        /// Choose a random file of the catalog, for `chose`. The first of `searches` that
        /// finds one counts.
        /// - Parameter gone: The file that was tried before.
        case chooseFromCatalog(gone: RelativePath?)
        /// Read the first bytes of this file, for `read`.
        case read(RelativePath)
        case ended(Verdict)
    }

    /// Where a random file of the catalog may come from.
    public struct Search: Equatable, Sendable {
        /// No file inside these folders, at any depth.
        public var outside: [Int64]
        /// No file directly in this folder.
        public var notDirectlyIn: Int64?

        public init(outside: [Int64] = [], notDirectlyIn: Int64? = nil) {
            self.outside = outside
            self.notDirectlyIn = notDirectlyIn
        }
    }

    private static let maxFiles = 3

    public private(set) var step = Step.findMount
    /// How the volume was mounted when the work began that now failed.
    public let mount: VolumeMount
    private let folderInDoubt: Folder?
    private let search: Search
    private let knownFile: RelativePath?
    private let listedFiles: [RelativePath]
    /// Whether the catalog has no files of this volume, so that `knownFile` is the only one.
    private let hasOnlyKnownFile: Bool
    private var goneFiles = 0

    /// - Parameters:
    ///   - folderInDoubt: The folder that failed or has files that failed. Nil if nothing
    ///     in the library is in doubt, or if `search` leaves out enough.
    ///   - search: Where to look for a file. It leaves out what may be gone.
    ///   - knownFile: A file that was read before, if it isn't in doubt.
    ///   - listedFiles: Files that were just listed. One of them is read if there is no
    ///     `knownFile`, or if that is gone and isn't one of them.
    public init(
        mount: VolumeMount,
        folderInDoubt: Folder? = nil,
        search: Search = Search(),
        knownFile: RelativePath? = nil,
        listedFiles: [RelativePath] = []
    ) {
        self.mount = mount
        self.folderInDoubt = folderInDoubt
        self.search = search
        self.knownFile = knownFile
        self.listedFiles = listedFiles
        hasOnlyKnownFile = false
    }

    /// For a volume without the library. The catalog has no files on it, so there is one file
    /// at most.
    ///
    /// If that one is gone, only the mount counts, as without any: it can have been renamed
    /// together with the folder that failed.
    public init(mount: VolumeMount, onlyFile: RelativePath?) {
        self.mount = mount
        folderInDoubt = nil
        search = Search()
        knownFile = onlyFile
        listedFiles = []
        hasOnlyKnownFile = true
    }

    /// - Parameter current: Nil if the volume isn't mounted, or if nobody knows.
    public mutating func foundMount(_ current: VolumeMount?) {
        if current != mount {
            step = .ended(.disconnected)
        } else if let knownFile {
            step = .read(knownFile)
        } else if hasOnlyKnownFile {
            step = .ended(.onlyMounted)
        } else if !listedFiles.isEmpty {
            step = .chooseFile(listedFiles)
        } else {
            step = .chooseFromCatalog(gone: nil)
        }
    }

    /// - Parameter file: Nil if there is none.
    public mutating func chose(_ file: RelativePath?) {
        if let file {
            step = .read(file)
        } else {
            step = .ended(goneFiles == 0 ? .onlyMounted : .disconnected)
        }
    }

    public mutating func read(_ file: RelativePath, _ result: UncachedReadResult) {
        switch result {
        case .succeeded:
            step = .ended(.answers(file))
        case .failed:
            step = .ended(.disconnected)
        case .gone where hasOnlyKnownFile:
            step = .ended(.onlyMounted)
        case .gone:
            goneFiles += 1
            step = if goneFiles == Self.maxFiles {
                .ended(.disconnected)
            } else if goneFiles == 1, file == knownFile, !listedFiles.isEmpty, !listedFiles.contains(file) {
                // It was there a moment ago, so it says more than a random one. Unless the gone
                // file was listed too: then the folder was renamed since, with all of them.
                .chooseFile(listedFiles)
            } else {
                .chooseFromCatalog(gone: file)
            }
        }
    }

    /// Where to look for the next file, the best place first.
    ///
    /// The gone file may be in a folder that was renamed. The next one comes from outside
    /// that folder:
    /// - If a folder is in doubt, it may have been renamed together with the file. That was
    ///   the deepest folder they share, or one above.
    /// - Without one, nobody knows which folder it was. The outermost one contains the
    ///   renamed one for sure. If there is no file outside of it, the next one inside
    ///   follows.
    ///
    /// If all that finds nothing, any file does.
    /// - Parameter folders: The folders that the gone file is in, from the outermost to the
    ///   deepest. Without the root folder: everything is inside that one, so looking outside
    ///   it would go through the whole catalog and find nothing.
    public func searches(afterGoneFileIn folders: [Folder]) -> [Search] {
        let mayBeRenamed = if let folderInDoubt {
            folders.last { folderInDoubt.path.isInside($0.path) }.map { [$0] } ?? []
        } else {
            folders
        }
        return mayBeRenamed.map {
            Search(outside: search.outside + [$0.id], notDirectlyIn: search.notDirectlyIn)
        } + [search]
    }
}
