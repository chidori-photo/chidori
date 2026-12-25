import Foundation
import ChidoriServices

/// Filesystem adapter checking whether a resolved media path or folder is present.
///
/// Uses `attributesOfItem` rather than `fileExists` so symlinks and
/// directories are not reported as present media, nor files as folders. Only
/// not-found errors map to false. All others are thrown as `FileSystemError`, so
/// that the resolver doesn't claim that the file is missing.
public struct LocalMediaItemFileProbe: MediaItemFileProbing, Sendable {
    public init() {}

    public func isPresent(atPath path: String) throws -> Bool {
        try has(.typeRegular, atPath: path)
    }

    public func isFolderPresent(atPath path: String) throws -> Bool {
        try has(.typeDirectory, atPath: path)
    }

    private func has(_ type: FileAttributeType, atPath path: String) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            return attributes[.type] as? FileAttributeType == type
        } catch {
            let error = LocalFileSystem.mapError(error)
            guard error == .notFound else {
                throw error
            }
            return false
        }
    }
}
