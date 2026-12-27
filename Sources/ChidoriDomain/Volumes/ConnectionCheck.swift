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
    private var goneFiles = 0

    /// - Parameters:
    ///   - folderInDoubt: The folder that failed or has files that failed.
    ///   - search: Where to look for a file. It leaves out what may be gone.
    ///   - knownFile: A file that was read before, if it isn't in doubt.
    ///   - listedFiles: Files that were just listed. One of them is read if there is no
    ///     `knownFile`.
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
    }

    /// - Parameter current: Nil if the volume isn't mounted, or if nobody knows.
    public mutating func foundMount(_ current: VolumeMount?) {
        if current != mount {
            step = .ended(.disconnected)
        } else if let knownFile {
            step = .read(knownFile)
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
        case .gone:
            goneFiles += 1
            step = goneFiles < Self.maxFiles ? .chooseFromCatalog(gone: file) : .ended(.disconnected)
        }
    }

    /// Where to look for the next file, the best place first.
    ///
    /// The gone file and the folder in doubt may both be in a folder that was renamed. So the
    /// next file comes from outside the deepest folder they share, or from anywhere if there
    /// is none outside.
    /// - Parameter folders: The folders that the gone file is in, from the outermost to the
    ///   deepest. Without the root folder: everything is inside that one, so looking outside
    ///   it would go through the whole catalog and find nothing.
    public func searches(afterGoneFileIn folders: [Folder]) -> [Search] {
        let shared = folders.last { folderInDoubt?.path.isInside($0.path) == true }
        return [shared].compactMap { $0 }.map(leavingOut) + [search]
    }

    private func leavingOut(_ folder: Folder) -> Search {
        Search(outside: search.outside + [folder.id], notDirectlyIn: search.notDirectlyIn)
    }
}
