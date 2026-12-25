import Darwin
import Foundation
import ChidoriDomain
import ChidoriServices

/// Sharded local file store for disposable thumbnail JPEGs.
public struct LocalThumbnailFileStore: ThumbnailFileStore, Sendable {
    /// Upper bound accepted for a thumbnail file; larger files are corrupt.
    public static let maxThumbnailBytes = 8 * 1024 * 1024

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    let rootURL: URL

    /// Returns whether bytes are a structurally complete JPEG: an SOI marker
    /// at the start, an EOI marker at the end, and a bounded size. Full pixel
    /// decoding happens in `ThumbnailDecoding`, which has damaged files made
    /// again.
    public static func isValidJPEG(_ data: Data) -> Bool {
        guard data.count >= 4, data.count <= maxThumbnailBytes else {
            return false
        }
        let start = data.startIndex
        let end = data.endIndex
        return data[start] == 0xFF
            && data[start + 1] == 0xD8
            && data[start + 2] == 0xFF
            && data[end - 2] == 0xFF
            && data[end - 1] == 0xD9
    }

    public func readThumbnail(for key: ThumbnailKey) throws -> Data? {
        let url = fileURL(for: key)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            if isMissingFile(error) {
                return nil
            }
            throw ThumbnailCacheError.storageFailure
        }
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
            removeIfUnchanged(key, original: attributes)
            return nil
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size > 0, size <= Int64(Self.maxThumbnailBytes) else {
            removeIfUnchanged(key, original: attributes)
            return nil
        }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var bounded = Data()
            let limit = Self.maxThumbnailBytes + 1
            while bounded.count < limit {
                let remaining = limit - bounded.count
                guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else {
                    break
                }
                bounded.append(chunk)
            }
            data = bounded
        } catch {
            if isMissingFile(error) {
                return nil
            }
            throw ThumbnailCacheError.storageFailure
        }
        guard data.count <= Self.maxThumbnailBytes, Self.isValidJPEG(data) else {
            removeIfUnchanged(key, original: attributes)
            return nil
        }
        return data
    }

    /// Removes only the same file that was inspected; an atomic writer may
    /// have replaced a corrupt file with a valid one in the meantime.
    private func removeIfUnchanged(_ key: ThumbnailKey, original: [FileAttributeKey: Any]) {
        let originalNumber = (original[.systemFileNumber] as? NSNumber)?.uint64Value
        let originalSize = (original[.size] as? NSNumber)?.int64Value
        try? withFolder(of: key) { folder, name in
            var current = stat()
            guard fstatat(folder, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_ino == originalNumber, current.st_size == originalSize else {
                return
            }
            try Self.unlink(name, in: folder)
        }
    }

    public func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {
        guard Self.isValidJPEG(data) else {
            throw ThumbnailCacheError.invalidEntry
        }
        let url = fileURL(for: key)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            throw ThumbnailCacheError.storageFailure
        }
    }

    public func removeThumbnail(for key: ThumbnailKey) throws {
        try withFolder(of: key) { folder, name in
            try Self.unlink(name, in: folder)
        }
    }

    /// Opens the folder of a thumbnail for `body`, which also gets the name of its file. Does
    /// nothing if there is no such folder, or a link or a file is in the place of one.
    ///
    /// Each folder is opened relative to the one above it. `FileManager` would follow a link
    /// on the way, and could delete something outside the cache.
    private func withFolder(
        of key: ThumbnailKey,
        _ body: (_ folder: Int32, _ name: String) throws -> Void
    ) throws {
        // "thumbs", the two folders in it, and the file.
        let parts = key.relativePath.split(separator: "/").map(String.init)
        try Self.withFolder(rootURL.path, in: AT_FDCWD, followingLink: true) { root in
            try Self.withFolder(parts[0], in: root) { thumbs in
                try Self.withFolder(parts[1], in: thumbs) { first in
                    try Self.withFolder(parts[2], in: first) { second in
                        try body(second, parts[3])
                    }
                }
            }
        }
    }

    /// Deletes a file, or a link itself. Unlike `FileManager`, `unlinkat` never deletes a
    /// folder. A folder stays without an error, because trying again would never help.
    static func unlink(_ name: String, in folder: Int32) throws {
        guard unlinkat(folder, name, 0) != 0, errno != ENOENT else {
            return
        }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFDIR else {
            throw ThumbnailCacheError.storageFailure
        }
    }

    private func fileURL(for key: ThumbnailKey) -> URL {
        // ThumbnailKey hex is validated lowercase ASCII, so appending each
        // path component cannot escape the cache root.
        let relative = key.relativePath.split(separator: "/").map(String.init)
        return relative.reduce(rootURL) { partial, component in
            partial.appendingPathComponent(component, isDirectory: false)
        }
    }

    private func isMissingFile(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileNoSuchFileError
                || nsError.code == NSFileReadNoSuchFileError
        }
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == ENOENT
    }
}
