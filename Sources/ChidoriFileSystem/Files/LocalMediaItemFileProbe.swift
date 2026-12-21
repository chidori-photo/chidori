import Foundation
import ChidoriServices

/// Filesystem adapter checking whether a resolved media path is present.
///
/// Uses `attributesOfItem` rather than `fileExists` so symlinks and
/// directories are not reported as present media. Only not-found errors map
/// to false; permission and I/O failures are rethrown so the resolver can
/// report an action failure rather than claiming the file is missing.
public struct LocalMediaItemFileProbe: MediaItemFileProbing, Sendable {
    public init() {}

    public func isPresent(atPath path: String) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            return attributes[.type] as? FileAttributeType == .typeRegular
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain,
               error.code == NSFileReadNoSuchFileError {
                return false
            }
            if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) {
                return false
            }
            if error.domain == NSCocoaErrorDomain,
               let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain,
               underlying.code == Int(ENOENT) {
                return false
            }
            throw error
        }
    }
}
