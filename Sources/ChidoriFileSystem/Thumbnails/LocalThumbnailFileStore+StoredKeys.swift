import Darwin
import Foundation
import ChidoriDomain
import ChidoriServices

extension LocalThumbnailFileStore {
    /// The most keys that are read from one folder. The keys are hashes, so files spread
    /// evenly over 65,536 folders, and a cache of a million thumbnails has about 15 in each.
    private static let maxKeysPerFolder = 10_000

    /// Calls `body` with the keys of the thumbnails that were saved before `date`, one
    /// folder at a time, so that a huge cache doesn't fill the memory.
    ///
    /// Only regular files count that have the name and the place of a thumbnail. Everything
    /// else is skipped, and no symbolic link is followed. `body` may delete the files with
    /// `deleteFile`, which leaves alone what has taken a thumbnail's place since.
    public func forEachFolderOfKeys(
        savedBefore date: Date,
        _ body: (_ keys: [ThumbnailKey], _ deleteFile: (ThumbnailKey) throws -> Void) throws -> Void
    ) throws {
        // Each folder is opened relative to the one above it, and `O_NOFOLLOW` refuses a
        // link. So this can't leave the cache, whatever is in there.
        try Self.withFolder(rootURL.path, in: AT_FDCWD, followingLink: true) { root in
            try Self.withFolder("thumbs", in: root) { thumbs in
                for first in 0..<256 {
                    try Self.withFolder(Self.hex(first), in: thumbs) { folder in
                        for second in 0..<256 {
                            try Self.withFolder(Self.hex(second), in: folder) { folder in
                                let keys = try Self.keys(
                                    in: folder, prefix: Self.hex(first) + Self.hex(second), savedBefore: date)
                                if !keys.isEmpty {
                                    try body(keys) { key in
                                        try Self.delete(key, in: folder, savedBefore: date)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func hex(_ byte: Int) -> String {
        String(format: "%02x", byte)
    }

    /// Opens a folder for `body`. Returns nil if there is none by that name, or something
    /// else, such as a link.
    @discardableResult
    private static func withFolder<T>(
        _ name: String,
        in parent: Int32,
        followingLink: Bool = false,
        _ body: (Int32) throws -> T
    ) throws -> T? {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (followingLink ? 0 : O_NOFOLLOW)
        let folder = openat(parent, name, flags)
        guard folder >= 0 else {
            let reason = errno
            if reason == ENOENT || reason == ENOTDIR || reason == ELOOP {
                return nil
            }
            throw ThumbnailCacheError.storageFailure
        }
        defer { close(folder) }
        return try body(folder)
    }

    /// Reads all names before anything is deleted, because deleting while reading a folder
    /// can make macOS skip some.
    private static func keys(
        in folder: Int32,
        prefix: String,
        savedBefore date: Date
    ) throws -> [ThumbnailKey] {
        // `closedir` also closes the number it was given, so it gets a copy.
        let copy = dup(folder)
        guard copy >= 0 else {
            throw ThumbnailCacheError.storageFailure
        }
        guard let stream = fdopendir(copy) else {
            close(copy)
            throw ThumbnailCacheError.storageFailure
        }
        defer { closedir(stream) }
        var keys: [ThumbnailKey] = []
        while keys.count < maxKeysPerFolder, let entry = readdir(stream) {
            // The name is a C array of fixed size inside the entry, which Swift shows as a
            // tuple. This reads it up to its end.
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            guard name.hasPrefix(prefix), name.hasSuffix(".jpg"),
                  let key = try? ThumbnailKey(hex: String(name.dropLast(4))) else {
                continue
            }
            if isFile(name, in: folder, savedBefore: date) {
                keys.append(key)
            }
        }
        return keys
    }

    private static func isFile(_ name: String, in folder: Int32, savedBefore date: Date) -> Bool {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else {
            return false
        }
        let saved = info.st_mtimespec
        return Double(saved.tv_sec) + Double(saved.tv_nsec) / 1e9 < date.timeIntervalSince1970
    }

    /// Deletes by name in the open folder. A path would be followed again from its start, and
    /// could lead out of the cache by now.
    private static func delete(_ key: ThumbnailKey, in folder: Int32, savedBefore date: Date) throws {
        let name = key.hex + ".jpg"
        guard isFile(name, in: folder, savedBefore: date) else {
            return
        }
        // Even if something takes its place right now, `unlinkat` deletes neither a folder
        // nor what a link leads to.
        guard unlinkat(folder, name, 0) == 0 || errno == ENOENT else {
            throw ThumbnailCacheError.storageFailure
        }
    }
}
