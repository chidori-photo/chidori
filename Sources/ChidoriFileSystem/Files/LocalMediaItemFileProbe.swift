import Foundation
import ChidoriServices

/// Filesystem adapter checking whether a resolved media path is present.
///
/// Uses `attributesOfItem` rather than `fileExists` so symlinks and
/// directories are not reported as present media, and missing paths map to
/// false without exposing a Foundation error to the presentation layer.
public struct LocalMediaItemFileProbe: MediaItemFileProbing, Sendable {
    public init() {}

    public func isPresent(atPath path: String) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            return attributes[.type] as? FileAttributeType == .typeRegular
        } catch {
            return false
        }
    }
}
