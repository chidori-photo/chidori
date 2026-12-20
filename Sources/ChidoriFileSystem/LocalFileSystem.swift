import Foundation
import ChidoriServices

/// Read-only filesystem adapter backed by `FileManager`.
///
/// This type exposes only directory listing and metadata reads. It has no
/// APIs that write, move or modify originals (system invariant S1). Methods are
/// synchronous and blocking; callers run them from a service actor, never the
/// main actor.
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

        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: path)
        } catch {
            throw Self.mapError(error)
        }

        let baseURL = URL(fileURLWithPath: path, isDirectory: true)
        var entries: [FileEntry] = []
        entries.reserveCapacity(names.count)
        for name in names {
            let itemURL = baseURL.appendingPathComponent(name)
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try fileManager.attributesOfItem(atPath: itemURL.path)
            } catch {
                throw Self.mapError(error)
            }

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
                modifiedAt = Self.epochMilliseconds(from: date)
            } else {
                modifiedAt = nil
            }
            let fileSize: Int64?
            if kind == .regularFile {
                fileSize = (attributes[.size] as? NSNumber)?.int64Value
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
        }
        entries.sort { $0.name < $1.name }
        return entries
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
            case Int(ENODEV), Int(ENXIO), Int(ENOTCONN), Int(ESTALE), Int(EIO),
                 Int(ETIMEDOUT), Int(EHOSTUNREACH), Int(ENETUNREACH), Int(EHOSTDOWN):
                return .unavailable
            default:
                return .ioFailure(Int32(nsError.code))
            }
        }
        return .ioFailure(Int32(nsError.code))
    }
}
