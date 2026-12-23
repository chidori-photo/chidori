import CryptoKit
import Darwin
import Foundation
import ChidoriDomain
import ChidoriServices

/// Quick content fingerprint adapter using POSIX reads and CryptoKit SHA-256.
///
/// Reads at most three 64 KiB samples (head, middle and tail) for files larger
/// than 192 KiB, or the whole file when it is no larger than that. Symlinks
/// are rejected with `O_NOFOLLOW`; `O_NONBLOCK` prevents opening a FIFO from
/// hanging, and only regular files are accepted after `fstat`. Reads can block,
/// so they must go through `NASReader`.
public struct FileContentHasher: ContentHasher, Sendable {
    static let sampleSize = 65_536

    /// Runs between the last read and the second look at the file. Only tests
    /// set it, to change a file at that moment.
    private let afterReading: (@Sendable () throws -> Void)?

    public init() {
        self.init(afterReading: nil)
    }

    init(afterReading: (@Sendable () throws -> Void)?) {
        self.afterReading = afterReading
    }

    public func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let descriptor = try Self.openDescriptor(path: path, flags: flags)
        // A read-only descriptor has no buffered writes to flush; all sampled
        // bytes were read through pread before this point, so a deferred close
        // error cannot change the fingerprint.
        defer { _ = close(descriptor) }

        var info = stat()
        try Self.loadStat(descriptor, into: &info)
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ContentHashingError.notRegularFile
        }
        let fileSize = Int64(info.st_size)
        guard fileSize >= 0 else {
            throw ContentHashingError.ioFailure(EIO)
        }

        var hasher = SHA256()
        if fileSize <= Int64(Self.sampleSize * 3) {
            try Self.hashRange(
                descriptor: descriptor,
                offset: 0,
                length: Int(fileSize),
                into: &hasher
            )
        } else {
            let sample = Int64(Self.sampleSize)
            let offsets: [Int64] = [
                0,
                (fileSize - sample) / 2,
                fileSize - sample,
            ]
            for offset in offsets {
                try Self.hashRange(
                    descriptor: descriptor,
                    offset: offset,
                    length: Self.sampleSize,
                    into: &hasher
                )
            }
        }

        try afterReading?()

        // A file that changed size while sampled would yield a torn hash;
        // reject it instead of storing a fingerprint for a different file.
        var after = stat()
        try Self.loadStat(descriptor, into: &after)
        guard (after.st_mode & S_IFMT) == S_IFREG,
              Int64(after.st_size) == fileSize else {
            throw ContentHashingError.ioFailure(EIO)
        }

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        do {
            return try ContentFingerprint(fileSize: fileSize, sha256: hex)
        } catch {
            throw ContentHashingError.ioFailure(EIO)
        }
    }

    private static func openDescriptor(path: String, flags: Int32) throws -> Int32 {
        while true {
            let descriptor = path.withCString { open($0, flags) }
            if descriptor >= 0 {
                return descriptor
            }
            if errno == EINTR {
                continue
            }
            throw mapErrno(errno)
        }
    }

    private static func loadStat(_ descriptor: Int32, into info: inout stat) throws {
        while fstat(descriptor, &info) != 0 {
            if errno == EINTR {
                continue
            }
            throw mapErrno(errno)
        }
    }

    private static func hashRange(
        descriptor: Int32,
        offset: Int64,
        length: Int,
        into hasher: inout SHA256
    ) throws {
        guard length > 0 else {
            return
        }
        var remaining = length
        var currentOffset = off_t(offset)
        var buffer = [UInt8](repeating: 0, count: min(length, sampleSize))
        while remaining > 0 {
            let toRead = min(remaining, buffer.count)
            let count = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                pread(descriptor, raw.baseAddress, toRead, currentOffset)
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                throw mapErrno(errno)
            }
            guard count > 0 else {
                // The file shrank or ended before the expected sample range.
                throw ContentHashingError.ioFailure(EIO)
            }
            hasher.update(data: Data(buffer[0..<count]))
            remaining -= count
            currentOffset += off_t(count)
        }
    }

    static func mapErrno(_ code: Int32) -> ContentHashingError {
        switch code {
        case ENOENT, ENOTDIR:
            return .notFound
        case EACCES, EPERM:
            return .permissionDenied
        case ELOOP, EFTYPE, EOPNOTSUPP:
            return .notRegularFile
        // As in `LocalFileSystem`: the connection check judges all others.
        case ENOTCONN, ETIMEDOUT:
            return .unavailable
        default:
            return .ioFailure(code)
        }
    }
}
