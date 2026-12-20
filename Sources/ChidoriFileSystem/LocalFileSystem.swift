// Stub adapter entry point; implementation follows tests.

import ChidoriServices

public struct LocalFileSystem: FileSystem, Sendable {
    public init() {}

    public func listDirectory(atPath path: String) throws -> [FileEntry] {
        throw FileSystemError.unavailable
    }
}
