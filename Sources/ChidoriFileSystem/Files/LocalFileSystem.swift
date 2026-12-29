import Darwin
import Foundation
import ChidoriServices

/// Read-only filesystem adapter backed by `FileManager`.
///
/// This type exposes only directory listing and metadata reads. It has no
/// APIs that write, move or modify originals (system invariant S1). All calls
/// can block, so they must go through `NASReader`.
public struct LocalFileSystem: FileSystem, Sendable {
    public init() {}

    /// Lists direct children of the directory at `path`, sorted by name.
    ///
    /// Symlinks are reported as `.symlink` (not followed as directories), and
    /// regular files include size in bytes and modification time in epoch
    /// milliseconds when the platform provides them.
    public func listDirectory(atPath path: String) throws -> [FileEntry] {
        let fileManager = FileManager.default
        // Inspect the target path itself instead of `fileExists`, which follows
        // symlinks and collapses permission errors into `false`.
        let rootAttributes: [FileAttributeKey: Any]
        do {
            rootAttributes = try fileManager.attributesOfItem(atPath: path)
        } catch {
            throw Self.mapError(error)
        }
        guard rootAttributes[.type] as? FileAttributeType == .typeDirectory else {
            throw FileSystemError.notDirectory
        }

        // Ask Foundation to prefetch the attributes while enumerating the
        // directory. On SMB, the directory enumeration already carries size,
        // timestamps and file type, so this avoids one synchronous round trip
        // per entry (which measured hundreds of milliseconds per small folder).
        let baseURL = URL(fileURLWithPath: path, isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        let itemURLs: [URL]
        do {
            itemURLs = try fileManager.contentsOfDirectory(
                at: baseURL,
                includingPropertiesForKeys: Array(keys),
                options: []
            )
        } catch {
            throw Self.mapError(error)
        }

        var entries: [FileEntry] = []
        entries.reserveCapacity(itemURLs.count)
        for itemURL in itemURLs {
            let name = itemURL.lastPathComponent
            let values: URLResourceValues
            do {
                values = try itemURL.resourceValues(forKeys: keys)
            } catch {
                throw Self.mapError(error)
            }

            if let kind = Self.kind(from: values),
               let modifiedAt = values.contentModificationDate.flatMap(Self.epochMilliseconds),
               kind != .regularFile || values.fileSize != nil {
                let fileSize: Int64?
                if kind == .regularFile {
                    fileSize = values.fileSize.map(Int64.init)
                } else {
                    fileSize = nil
                }
                entries.append(
                    FileEntry(
                        name: name,
                        kind: kind,
                        fileSize: fileSize,
                        modifiedAt: modifiedAt
                    )
                )
                continue
            }

            // Filesystems that do not prefetch a complete resource key set
            // fall back to the per-entry attributes lookup without changing
            // entry classification or metadata semantics.
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try fileManager.attributesOfItem(atPath: itemURL.path)
            } catch {
                throw Self.mapError(error)
            }
            entries.append(Self.entry(name: name, attributes: attributes))
        }
        entries.sort { $0.name < $1.name }
        return entries
    }

    /// Looks up one name with `lstat`, which doesn't follow a symlink.
    ///
    /// Only `ENOENT` means that nothing is there. `ENOTDIR`, for example, is
    /// about a folder above the name, so it is thrown like any other error.
    public func entryKind(atPath path: String) throws -> FileEntryKind? {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            guard code != ENOENT else {
                return nil
            }
            throw Self.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
        }
        // The file type is a number in some of the mode's bits, so compare it
        // instead of testing single bits.
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .regularFile
        case S_IFLNK: return .symlink
        default: return .other
        }
    }

    /// Looks up one name with `lstat`, with its size and modification time, or
    /// nil when nothing is there.
    public func entry(atPath path: String) throws -> FileEntry? {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            guard code != ENOENT else {
                return nil
            }
            throw Self.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
        }
        let kind: FileEntryKind
        switch info.st_mode & S_IFMT {
        case S_IFDIR: kind = .directory
        case S_IFREG: kind = .regularFile
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        let name = String(path.split(separator: "/").last ?? "")
        return FileEntry(
            name: name,
            kind: kind,
            fileSize: kind == .regularFile ? Int64(info.st_size) : nil,
            modifiedAt: Self.modificationTime(of: info)
        )
    }

    public func folderModificationTime(atPath path: String) throws -> Int64? {
        guard let entry = try entry(atPath: path) else {
            throw FileSystemError.notFound
        }
        guard entry.kind == .directory else {
            throw FileSystemError.notDirectory
        }
        return entry.modifiedAt
    }

    /// The modification time in epoch milliseconds, exactly as listings give it.
    ///
    /// Listings get their times from Foundation. The same steps give the same
    /// time here: a `Date` counts seconds since 2001 as a `Double`, and
    /// `epochMilliseconds` rounds it.
    static func modificationTime(of info: stat) -> Int64? {
        let time = info.st_mtimespec
        return epochMilliseconds(from: Date(
            timeIntervalSinceReferenceDate: Double(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
                + 1.0e-9 * Double(time.tv_nsec)
        ))
    }

    private static func kind(from values: URLResourceValues) -> FileEntryKind? {
        if values.isSymbolicLink == true {
            return .symlink
        }
        if values.isDirectory == true {
            return .directory
        }
        if values.isRegularFile == true {
            return .regularFile
        }
        // Only classify as `.other` when all three prefetched type keys are
        // present and false; a partial prefetch must fall back to attributes.
        guard values.isSymbolicLink != nil,
              values.isDirectory != nil,
              values.isRegularFile != nil else {
            return nil
        }
        return .other
    }

    private static func entry(
        name: String,
        attributes: [FileAttributeKey: Any]
    ) -> FileEntry {
        let kind: FileEntryKind
        switch attributes[.type] as? FileAttributeType {
        case .typeDirectory:
            kind = .directory
        case .typeRegular:
            kind = .regularFile
        case .typeSymbolicLink:
            kind = .symlink
        default:
            kind = .other
        }

        // Store epoch milliseconds as a plain integer so ordering and
        // equality are exact across platforms. Non-finite or out-of-range
        // dates become nil instead of trapping.
        let modifiedAt: Int64?
        if let date = attributes[.modificationDate] as? Date {
            modifiedAt = epochMilliseconds(from: date)
        } else {
            modifiedAt = nil
        }
        let fileSize: Int64?
        if kind == .regularFile {
            fileSize = (attributes[.size] as? NSNumber)?.int64Value
        } else {
            fileSize = nil
        }
        return FileEntry(
            name: name,
            kind: kind,
            fileSize: fileSize,
            modifiedAt: modifiedAt
        )
    }

    /// Converts a Foundation `Date` to epoch milliseconds without trapping on
    /// non-finite or out-of-range values.
    static func epochMilliseconds(from date: Date) -> Int64? {
        let milliseconds = date.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite else {
            return nil
        }
        return Int64(exactly: milliseconds.rounded())
    }

    /// Maps Foundation errors to typed `FileSystemError` cases.
    static func mapError(_ error: Error) -> FileSystemError {
        mapError(error, depth: 0)
    }

    private static func mapError(_ error: Error, depth: Int) -> FileSystemError {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                return .notFound
            case NSFileReadNoPermissionError:
                return .permissionDenied
            default:
                // Cocoa often wraps the real POSIX failure in its user info.
                if depth < 3,
                   let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
                    return mapError(underlying, depth: depth + 1)
                }
                return .ioFailure(Int32(nsError.code))
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch nsError.code {
            case Int(ENOENT):
                return .notFound
            case Int(EACCES), Int(EPERM):
                return .permissionDenied
            case Int(ENOTDIR):
                return .notDirectory
            // Seen only during outages (decision 0016). Every other error can
            // also be about one folder, so the connection check judges it.
            case Int(ENOTCONN), Int(ETIMEDOUT):
                return .unavailable
            default:
                return .ioFailure(Int32(nsError.code))
            }
        }
        return .ioFailure(Int32(nsError.code))
    }
}
