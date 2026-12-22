import Darwin
import Dispatch
import Foundation
import ChidoriDomain
import ChidoriServices

/// Reads the mount table and a file's first bytes for the connection check
/// (decision 0016).
///
/// The blocking calls run on a queue of their own. Swift's shared thread pool
/// has only about one thread per CPU core, so a few calls blocked by a stalled
/// NAS would stop all other background work. The queue is `concurrent`, so one
/// blocked call doesn't hold up the next check either.
public struct SystemVolumeConnection: VolumeConnection, Sendable {
    private static let queue = DispatchQueue(
        label: "chidori.volume-connection",
        qos: .userInitiated,
        attributes: .concurrent
    )
    /// Enough to make the NAS answer. A multiple of the memory page size, as
    /// `F_NOCACHE` can't bypass the cache for part of a page.
    private static let readSize = 16_384

    private let mountResolver: any VolumeMountResolver
    private let timeLimit: DispatchTimeInterval
    private let read: @Sendable (String) -> UncachedReadResult

    public init(mountResolver: any VolumeMountResolver = SystemVolumeMountResolver()) {
        self.init(mountResolver: mountResolver, timeLimit: .seconds(60), read: Self.readUncached)
    }

    /// Internal test hook so tests can block or observe the read and shorten
    /// the time limit.
    init(
        mountResolver: any VolumeMountResolver,
        timeLimit: DispatchTimeInterval,
        read: @escaping @Sendable (String) -> UncachedReadResult
    ) {
        self.mountResolver = mountResolver
        self.timeLimit = timeLimit
        self.read = read
    }

    public func currentMount(of volume: Volume) async throws -> VolumeMount? {
        let mountResolver = self.mountResolver
        return try await run(orAfterTimeLimit: nil) {
            guard let path = mountResolver.mountPath(for: volume),
                  let sessionID = Self.sessionID(ofMountAt: path) else {
                return nil
            }
            return VolumeMount(path: path, sessionID: sessionID)
        }
    }

    public func readFirstBytes(atPath path: String) async throws -> UncachedReadResult {
        let read = self.read
        return try await run(orAfterTimeLimit: .failed) { read(path) }
    }

    /// Runs blocking work on the queue and waits for it, but no longer than the
    /// time limit or until the calling task is canceled. Nothing can end the
    /// blocked call itself; its late result is ignored.
    private func run<Value: Sendable>(
        orAfterTimeLimit fallback: Value,
        _ work: @escaping @Sendable () -> Value
    ) async throws -> Value {
        let result = FirstResult<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                result.wait(with: continuation)
                Self.queue.async { result.finish(.success(work())) }
                Self.queue.asyncAfter(deadline: .now() + timeLimit) {
                    result.finish(.success(fallback))
                }
            }
        } onCancel: {
            result.finish(.failure(CancellationError()))
        }
    }

    /// Finds a mount's `f_fsid` in the mount table. `MNT_NOWAIT` returns what
    /// the kernel knows, without asking the NAS.
    static func sessionID(ofMountAt path: String) -> UInt64? {
        let known = getfsstat(nil, 0, MNT_NOWAIT)
        guard known > 0 else {
            return nil
        }
        // Leave room for volumes mounted between the two calls.
        var mounts = Array(repeating: statfs(), count: Int(known) + 8)
        let size = Int32(mounts.count * MemoryLayout<statfs>.stride)
        let count = getfsstat(&mounts, size, MNT_NOWAIT)
        guard count > 0 else {
            return nil
        }
        for mount in mounts.prefix(Int(count)) {
            // C's fixed-size `char[]` arrives in Swift as a tuple, so read it
            // through its raw bytes up to the terminating zero.
            let mountPath = withUnsafeBytes(of: mount.f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if mountPath == path {
                let high = UInt32(bitPattern: mount.f_fsid.val.0)
                let low = UInt32(bitPattern: mount.f_fsid.val.1)
                return UInt64(high) << 32 | UInt64(low)
            }
        }
        return nil
    }

    /// Reads the start of a file with `F_NOCACHE`, so that the answer can't
    /// come from the Mac's memory while the NAS is gone.
    static func readUncached(atPath path: String) -> UncachedReadResult {
        // `O_NONBLOCK` keeps opening a FIFO from waiting for a writer.
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .gone : .failed
        }
        defer { close(descriptor) }
        guard fcntl(descriptor, F_NOCACHE, 1) != -1 else {
            return .failed
        }
        let buffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: readSize,
            alignment: readSize
        )
        defer { buffer.deallocate() }
        let count = pread(descriptor, buffer.baseAddress, readSize, 0)
        guard count >= 0 else {
            return .failed
        }
        return count > 0 ? .succeeded : .gone
    }
}

/// Resumes a waiting caller with the first of several possible results: the
/// work's, the time limit's or the cancellation's.
///
/// A continuation must be resumed exactly once, and the result can come from
/// any thread, even before the caller waits. `@unchecked Sendable` tells the
/// compiler that the lock makes sharing this object safe.
private final class FirstResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, any Error>?
    private var continuation: CheckedContinuation<Value, any Error>?

    func wait(with continuation: CheckedContinuation<Value, any Error>) {
        let early = lock.withLock {
            if result == nil {
                self.continuation = continuation
            }
            return result
        }
        if let early {
            continuation.resume(with: early)
        }
    }

    func finish(_ newResult: Result<Value, any Error>) {
        let waiting = lock.withLock {
            guard result == nil else {
                return nil as CheckedContinuation<Value, any Error>?
            }
            result = newResult
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: newResult)
    }
}
