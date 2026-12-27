import Foundation

/// The names of LightCraft's files.
enum LibraryFile {
    static let snapshot = "catalog.snap"
    static let log = "catalog.log"
    static let lock = "catalog.lock"
    static let segments = "segments"
    static let damagedLogPrefix = "catalog.log.damaged-"
    static let moves = "moves"
}

/// A copy of a library's files, which takes no time and no space on the same APFS volume.
struct LibraryClone {
    let folder: URL
    let hasLog: Bool
    /// Only their names, sorted.
    let damagedLogs: [String]
    /// Of the files that LightCraft kept when it upgraded the library.
    let keptCopies: Int

    /// Clones what the takeover reads while no other program can open the library. `copy` must
    /// not exist yet, and is removed again if anything fails.
    init(of library: URL, to copy: URL) throws {
        guard !isInside(library, copy) else { throw LibraryRefusal.copyInsideLibrary }
        self = try withLibraryLock(library) {
            guard mkdir(copy.path, 0o700) == 0 else {
                throw errno == EEXIST ? LibraryRefusal.copyExists : .failed(copy.lastPathComponent, errno: errno)
            }
            do {
                return try Self(cloning: library, into: copy)
            } catch {
                try? FileManager.default.removeItem(at: copy)
                throw error
            }
        }
    }

    private init(cloning library: URL, into folder: URL) throws {
        self.folder = folder
        let names = try FileManager.default.contentsOfDirectory(atPath: library.path)
        guard names.contains(LibraryFile.snapshot) else { throw LibraryRefusal.notALibrary }
        hasLog = names.contains(LibraryFile.log)
        damagedLogs = names.filter { $0.hasPrefix(LibraryFile.damagedLogPrefix) }.sorted()
        // Such as `catalog.snap.v14-7`, and `catalog.snap.v14-7-2` if there was one already.
        keptCopies = names.count { $0.wholeMatch(of: /catalog\.(snap|log)\.v[0-9]+-[0-9]+(-[0-9]+)?/) != nil }
        if names.contains(LibraryFile.moves) { try requireNoMoves(library) }
        try Self.clone(LibraryFile.snapshot, from: library, to: folder)
        if hasLog { try Self.clone(LibraryFile.log, from: library, to: folder) }
        guard names.contains(LibraryFile.segments) else { return }
        // A link could lead to the segments of another library.
        close(try openEntry(library, LibraryFile.segments, type: S_IFDIR))
        guard mkdir(folder.appending(path: LibraryFile.segments).path, 0o700) == 0 else {
            throw LibraryRefusal.failed(LibraryFile.segments, errno: errno)
        }
        // Also those that the snapshot doesn't list, such as after a crash: it isn't read yet.
        for name in try FileManager.default.contentsOfDirectory(atPath: library.appending(path: LibraryFile.segments).path) {
            try Self.clone("\(LibraryFile.segments)/\(name)", from: library, to: folder)
        }
    }

    private static func clone(_ name: String, from library: URL, to copy: URL) throws {
        let source = try openEntry(library, name)
        defer { close(source) }
        // Clones what was opened and looked at, even if the name leads elsewhere by now.
        guard fclonefileat(source, AT_FDCWD, copy.appending(path: name).path, 0) == 0 else {
            throw LibraryRefusal.failed(name, errno: errno)
        }
    }
}

/// Refuses a library in which LightCraft was stopped while it moved files.
///
/// It writes a note into the folder `moves` before it moves files, and removes it as soon as the
/// catalog has the new paths (`move_intent.rs`). Until then, a file can be at either place. When
/// LightCraft opens the library, it looks where the files are, and only LightCraft can do that: the
/// disks have to be connected. Other files there say nothing about paths.
private func requireNoMoves(_ library: URL) throws {
    close(try openEntry(library, LibraryFile.moves, type: S_IFDIR))
    let count = try FileManager.default.contentsOfDirectory(atPath: library.appending(path: LibraryFile.moves).path)
        .count { $0.hasSuffix(".json") }
    guard count == 0 else { throw LibraryRefusal.unfinishedMoves(count) }
}

/// Whether a new `path` would be in `folder` or deeper inside it. It asks for the folders themselves,
/// because one folder can have several paths: through links, or in other case.
func isInside(_ folder: URL, _ path: URL) -> Bool {
    var outer = stat()
    guard stat(folder.path, &outer) == 0 else { return false }
    var place = path.absoluteURL.deletingLastPathComponent().resolvingSymlinksInPath()
    while true {
        var status = stat()
        if stat(place.path, &status) == 0, status.st_dev == outer.st_dev, status.st_ino == outer.st_ino { return true }
        guard place.path != "/" else { return false }
        place.deleteLastPathComponent()
    }
}

/// Opens a file or folder of the library for reading. Never through a link, and never makes one.
private func openEntry(_ library: URL, _ name: String, type: mode_t = S_IFREG) throws -> Int32 {
    // Without `O_NONBLOCK`, opening a named pipe would wait forever.
    let entry = open(library.appending(path: name).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard entry >= 0 else {
        throw errno == ELOOP ? LibraryRefusal.notAFile(name) : .failed(name, errno: errno)
    }
    var status = stat()
    guard fstat(entry, &status) == 0, status.st_mode & S_IFMT == type else {
        close(entry)
        throw LibraryRefusal.notAFile(name)
    }
    return entry
}

/// Runs `body` while no LightCraft can open the library, or refuses if one has it open.
///
/// LightCraft holds a lock (`flock`) on `catalog.lock` as long as a library is open. macOS gives
/// one to a program that only reads the file too. LightCraft also writes a note about who has
/// the lock; this program doesn't, because it changes nothing in the library.
func withLibraryLock<Result>(_ library: URL, _ body: () throws -> Result) throws -> Result {
    let file: Int32
    do {
        file = try openEntry(library, LibraryFile.lock)
    } catch LibraryRefusal.failed(_, errno: ENOENT) {
        let hasSnapshot = FileManager.default.fileExists(atPath: library.appending(path: LibraryFile.snapshot).path)
        throw hasSnapshot ? LibraryRefusal.noLockFile : .notALibrary
    }
    defer { close(file) }
    guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
        throw errno == EWOULDBLOCK ? LibraryRefusal.isOpen : .failed(LibraryFile.lock, errno: errno)
    }
    // Closing the file isn't enough: a program that another thread is just starting has a copy
    // of it for a moment, and the lock would last as long as that.
    defer { flock(file, LOCK_UN) }
    return try body()
}
