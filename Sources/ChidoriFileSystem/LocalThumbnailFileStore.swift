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

    private let rootURL: URL

    /// Returns whether bytes are a structurally complete JPEG: an SOI marker
    /// at the start, an EOI marker at the end, and a bounded size. Full pixel
    /// decoding happens in the image decoder, which treats decode failures as
    /// cache misses.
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
            removeIfUnchanged(url, original: attributes)
            return nil
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size > 0, size <= Int64(Self.maxThumbnailBytes) else {
            removeIfUnchanged(url, original: attributes)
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
            removeIfUnchanged(url, original: attributes)
            return nil
        }
        return data
    }

    /// Removes only the same file that was inspected; an atomic writer may
    /// have replaced a corrupt file with a valid one in the meantime.
    private func removeIfUnchanged(_ url: URL, original: [FileAttributeKey: Any]) {
        guard let current = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return
        }
        let originalNumber = (original[.systemFileNumber] as? NSNumber)?.uint64Value
        let currentNumber = (current[.systemFileNumber] as? NSNumber)?.uint64Value
        let originalSize = (original[.size] as? NSNumber)?.int64Value
        let currentSize = (current[.size] as? NSNumber)?.int64Value
        guard originalNumber == currentNumber, originalSize == currentSize else {
            return
        }
        try? FileManager.default.removeItem(at: url)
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
        let url = fileURL(for: key)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if isMissingFile(error) {
                return
            }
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
