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
///
/// It reads past the Mac's memory (`F_NOCACHE`). That can still have the content
/// of an earlier file for one that took its place with the same size and time,
/// and then a label would stay with the wrong photo
/// (docs/benchmarks/folder-times.md). On the NAS, that works for any part of a
/// file, so the samples may begin and end anywhere.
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
        /// Whether the file is still the one that the caller means.
        func isExpected(_ info: stat) -> Bool {
            Int64(info.st_size) == size && LocalFileSystem.modificationTime(of: info).map {
                KnownFile.isSameTime($0, modifiedAt)
            } == true
        }
        guard isExpected(info) else {
            throw ContentHashingError.fileChanged
        }
        // No fingerprint is better than one that may be of another photo: the next
        // check tries again.
        guard fcntl(descriptor, F_NOCACHE, 1) != -1 else {
            throw Self.mapErrno(errno)
        }

        var hasher = SHA256()
        if size <= Int64(Self.sampleSize * 3) {
            try Self.hashRange(
                descriptor: descriptor,
                offset: 0,
                length: Int(size),
                into: &hasher
            )
        } else {
            let sample = Int64(Self.sampleSize)
            let offsets: [Int64] = [
                0,
                (size - sample) / 2,
                size - sample,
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

        // A file that was written to meanwhile could yield a mix of two photos. Both
        // looks are at the same open file, so here even its time must be exactly the
        // same.
        let before = info
        try Self.loadStat(descriptor, into: &info)
        guard info.st_size == before.st_size,
              info.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw ContentHashingError.fileChanged
        }

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        do {
            return try ContentFingerprint(fileSize: size, sha256: hex)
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
