import Darwin
import Foundation
import ChidoriDomain
import ChidoriServices

/// The temporary copy on the Mac and the backup folder on the NAS.
///
/// Each call on the NAS opens the top folder of the volume first and then the
/// backup folder inside it, and asks macOS which mount they really belong to.
/// Everything after that is relative to the opened folder (`openat`, `renameat`, ...) instead of a path, so it
/// can't land on the Mac even if the volume disappears in between.
public struct SystemBackupFileStore: BackupFileStore {
    private static let temporaryPrefix = "chidori-catalog-backup-"

    private let temporaryDirectory: URL

    public init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.temporaryDirectory = temporaryDirectory
    }

    // MARK: - On the Mac

    public func makeTemporaryFolder() throws -> String {
        let fileManager = FileManager.default
        do {
            for name in try fileManager.contentsOfDirectory(atPath: temporaryDirectory.path)
            where name.hasPrefix(Self.temporaryPrefix) {
                // One that can't be removed only takes up space.
                try? fileManager.removeItem(at: temporaryDirectory.appendingPathComponent(name))
            }
            let folder = temporaryDirectory
                .appendingPathComponent(Self.temporaryPrefix + UUID().uuidString, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
            return folder.path
        } catch CocoaError.fileWriteOutOfSpace {
            throw CatalogBackupError.macFull
        } catch {
            throw CatalogBackupError.catalogNotCopied
        }
    }

    public func removeTemporaryFolder(atPath path: String) throws {
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            throw CatalogBackupError.catalogNotCopied
        }
    }

    public func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else {
            throw CatalogBackupError.catalogNotCopied
        }
        defer { close(file) }
        guard let data = Self.read(file, from: offset, count: count) else {
            throw CatalogBackupError.catalogNotCopied
        }
        return data
    }

    public func temporaryFileSize(atPath path: String) throws -> Int64 {
        guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64 else {
            throw CatalogBackupError.catalogNotCopied
        }
        return size
    }

    // MARK: - On the NAS

    public func fileNames(in folder: MountedBackupFolder) throws -> [String] {
        try withBackupFolder(folder) { folder in
            // `fdopendir` takes over the descriptor, so give it one of its own.
            let descriptor = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else {
                throw Self.error(errno)
            }
            guard let directory = fdopendir(descriptor) else {
                close(descriptor)
                throw Self.error(errno)
            }
            defer { closedir(directory) }
            var names: [String] = []
            while true {
                // The end and an error both return nil; only an error sets `errno`.
                errno = 0
                guard let entry = readdir(directory) else {
                    guard errno == 0 else {
                        throw Self.error(errno)
                    }
                    return names
                }
                // C's fixed-size `char[]` arrives in Swift as a tuple, so read it
                // through its raw bytes up to the terminating zero.
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                }
                if Self.isFile(name, type: entry.pointee.d_type, in: folder) {
                    names.append(name)
                }
            }
        }
    }

    public func write(_ data: Data, to name: String, at offset: Int64, in folder: MountedBackupFolder) throws {
        try withBackupFolder(folder) { folder in
            // `O_EXCL` fails if the file exists already.
            let creating = offset == 0 ? O_CREAT | O_EXCL : 0
            let file = openat(folder, name, O_WRONLY | O_NOFOLLOW | O_CLOEXEC | creating, 0o644)
            guard file >= 0 else {
                throw Self.error(errno)
            }
            defer { close(file) }
            // Keeps the data out of the Mac's cache, where it would push out
            // files that browsing needs.
            _ = fcntl(file, F_NOCACHE, 1)
            try data.withUnsafeBytes { bytes in
                var written = 0
                // `pwrite` may write less than it was given.
                while written < bytes.count {
                    let count = pwrite(
                        file, bytes.baseAddress?.advanced(by: written),
                        bytes.count - written, offset + Int64(written)
                    )
                    guard count > 0 else {
                        throw Self.error(errno)
                    }
                    written += count
                }
            }
            // Waits until the NAS has stored it. Doing this for every part keeps
            // a slow NAS from exceeding the time limit with the last one.
            guard fsync(file) == 0 else {
                throw Self.error(errno)
            }
        }
    }

    public func read(_ name: String, from offset: Int64, count: Int, in folder: MountedBackupFolder) throws -> Data {
        try withBackupFolder(folder) { folder in
            let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard file >= 0 else {
                throw Self.error(errno)
            }
            defer { close(file) }
            try Self.forgetCachedPart(of: file, from: offset, count: count)
            guard fcntl(file, F_NOCACHE, 1) != -1,
                  let data = Self.read(file, from: offset, count: count) else {
                throw Self.error(errno)
            }
            return data
        }
    }

    public func rename(_ name: String, to newName: String, in folder: MountedBackupFolder) throws {
        try withBackupFolder(folder) { folder in
            // `renameat` would replace an existing file.
            var found = stat()
            guard fstatat(folder, newName, &found, AT_SYMLINK_NOFOLLOW) != 0 else {
                throw CatalogBackupError.nasFailed
            }
            guard errno == ENOENT, renameat(folder, name, folder, newName) == 0 else {
                throw Self.error(errno)
            }
        }
    }

    public func remove(_ name: String, in folder: MountedBackupFolder) throws {
        try withBackupFolder(folder) { folder in
            // Without `AT_REMOVEDIR` this never removes a folder.
            guard unlinkat(folder, name, 0) == 0 else {
                throw Self.error(errno)
            }
        }
    }

    // MARK: - Helpers

    /// Opens the backup folder and makes sure that it belongs to its mount.
    private func withBackupFolder<Value>(
        _ folder: MountedBackupFolder, _ body: (Int32) throws -> Value
    ) throws -> Value {
        let top = open(folder.mount.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard top >= 0 else {
            // macOS answers `EPERM` when the user didn't allow access to the
            // volume. Anything else means that the volume is gone.
            throw errno == EPERM ? CatalogBackupError.noPermission : .notConnected
        }
        defer { close(top) }
        guard Self.sessionID(of: top) == folder.mount.sessionID else {
            throw CatalogBackupError.notConnected
        }
        // `O_NOFOLLOW_ANY` refuses a symlink anywhere in the path, which could
        // lead into the library or to the Mac.
        let descriptor = openat(
            top, folder.path.displayPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        )
        guard descriptor >= 0 else {
            throw errno == ENOENT || errno == ENOTDIR
                ? CatalogBackupError.folderMissing
                : Self.error(errno)
        }
        defer { close(descriptor) }
        // Another volume could be mounted somewhere inside this one.
        guard Self.sessionID(of: descriptor) == folder.mount.sessionID else {
            throw CatalogBackupError.folderMissing
        }
        return try body(descriptor)
    }

    /// The mount an open folder belongs to.
    private static func sessionID(of folder: Int32) -> UInt64? {
        var info = statfs()
        return fstatfs(folder, &info) == 0 ? SystemVolumeConnection.sessionID(of: info) : nil
    }

    /// Reads until `count` bytes or the end of the file, or returns nil on error.
    private static func read(_ file: Int32, from offset: Int64, count: Int) -> Data? {
        var data = Data(count: count)
        var total = 0
        while total < count {
            let result = data.withUnsafeMutableBytes { bytes in
                pread(file, bytes.baseAddress?.advanced(by: total), count - total, offset + Int64(total))
            }
            guard result >= 0 else {
                return nil
            }
            if result == 0 {
                break
            }
            total += result
        }
        return data.prefix(total)
    }

    /// Makes the Mac forget what it remembers of this part of a file.
    ///
    /// On the Mac's own disk, `F_NOCACHE` alone isn't enough: it doesn't keep new
    /// data in memory, but still answers from data that is already there. On the
    /// NAS it doesn't (docs/benchmarks/folder-times.md#what-the-mac-remembers).
    /// `mmap` makes the file appear as memory without reading it, and `msync` can
    /// throw that away.
    private static func forgetCachedPart(of file: Int32, from offset: Int64, count: Int) throws {
        // A mapping has to start at a multiple of the memory page size.
        let extra = offset % Int64(getpagesize())
        let length = count + Int(extra)
        guard let memory = mmap(nil, length, PROT_READ, MAP_SHARED, file, offset - extra),
              memory != MAP_FAILED else {
            throw error(errno)
        }
        defer { munmap(memory, length) }
        guard msync(memory, length, MS_INVALIDATE) == 0 else {
            throw error(errno)
        }
    }

    private static func isFile(_ name: String, type: UInt8, in folder: Int32) -> Bool {
        guard Int32(type) == DT_UNKNOWN else {
            return Int32(type) == DT_REG
        }
        var info = stat()
        return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_mode & S_IFMT == S_IFREG
    }

    static func error(_ code: Int32) -> CatalogBackupError {
        switch code {
        case ENOTCONN, ETIMEDOUT: .notConnected // Always a disconnect (decision 0016).
        case ENOSPC, EDQUOT: .nasFull
        case EACCES, EPERM, EROFS: .noPermission
        default: .nasFailed
        }
    }
}
