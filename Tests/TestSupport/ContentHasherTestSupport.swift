import ChidoriServices

extension ContentHashingError {
    /// The hashing error that matches a file system error, for fakes that check files.
    public init(fileSystem error: FileSystemError) {
        switch error {
        case .notFound: self = .notFound
        case .notDirectory: self = .notRegularFile
        case .permissionDenied: self = .permissionDenied
        case .unavailable, .timedOut: self = .unavailable
        case .ioFailure(let code): self = .ioFailure(code)
        }
    }
}
