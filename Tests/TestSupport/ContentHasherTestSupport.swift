import ChidoriServices

extension ContentHashingError {
    /// The hashing error that matches a file system error, for fakes that check files.
    public init(fileSystem error: FileSystemError) {
        switch error {
        case .notFound, .notDirectory: self = .notFound
        case .permissionDenied: self = .permissionDenied
        case .unavailable, .timedOut: self = .unavailable
        case .ioFailure(let code): self = .ioFailure(code)
        }
    }
}
