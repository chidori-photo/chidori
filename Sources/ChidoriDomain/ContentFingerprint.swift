// Stub entry point for content fingerprints; implementation follows tests.

public struct ContentFingerprint: Hashable, Sendable {
    public let fileSize: Int64
    public let sha256: String

    public init(fileSize: Int64, sha256: String) throws {
        self.fileSize = fileSize
        self.sha256 = sha256
    }
}
