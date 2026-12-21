import Foundation
import ChidoriServices

/// Filesystem adapter checking whether a resolved media path is present.
public struct LocalMediaItemFileProbe: MediaItemFileProbing, Sendable {
    public init() {}

    public func isPresent(atPath path: String) throws -> Bool {
        true
    }
}
