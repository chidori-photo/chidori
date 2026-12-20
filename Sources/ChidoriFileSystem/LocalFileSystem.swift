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
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw FileSystemError.notFound
        }
        guard isDirectory.boolValue else {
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

            let modifiedAt: Int64?
            if let date = attributes[.modificationDate] as? Date {
                // Store epoch milliseconds as a plain integer so ordering and
                // equality are exact across platforms.
                modifiedAt = Int64((date.timeIntervalSince1970 * 1000).rounded())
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

    static func epochMilliseconds(from date: Date) -> Int64? { nil }

    /// Maps Foundation errors to typed `FileSystemError` cases.
    static func mapError(_ error: Error) -> FileSystemError {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                return .notFound
            case NSFileReadNoPermissionError:
                return .permissionDenied
            default:
                break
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
            default:
                return .ioFailure(Int32(nsError.code))
            }
        }
        return .ioFailure(Int32(nsError.code))
    }
}
