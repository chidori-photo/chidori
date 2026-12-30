import Darwin
import ChidoriDomain
import ChidoriServices

/// Reads the mount table and a file's first bytes for the connection check
/// (decision 0016).
///
/// Its calls can block, so they must go through `NASReader`.
public struct SystemVolumeConnection: VolumeConnection, Sendable {
    /// Enough to make the NAS answer. A multiple of the memory page size, because
    /// on the Mac's own disk, `F_NOCACHE` can't bypass the cache for part of a page.
    /// On the NAS, any size would do
    /// (docs/benchmarks/folder-times.md#what-the-mac-remembers).
    private static let readSize = 16_384

    private let mountResolver: any VolumeMountResolver

    public init(mountResolver: any VolumeMountResolver = SystemVolumeMountResolver()) {
        self.mountResolver = mountResolver
    }

    public func currentMount(of volume: Volume) -> VolumeMount? {
        guard let path = mountResolver.mountPath(for: volume),
              let sessionID = Self.sessionID(ofMountAt: path) else {
            return nil
        }
        return VolumeMount(path: path, sessionID: sessionID)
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
                return sessionID(of: mount)
            }
        }
        return nil
    }

    static func sessionID(of mount: statfs) -> UInt64 {
        let high = UInt32(bitPattern: mount.f_fsid.val.0)
        let low = UInt32(bitPattern: mount.f_fsid.val.1)
        return UInt64(high) << 32 | UInt64(low)
    }

    /// Reads the start of a file with `F_NOCACHE`, so that the answer can't
    /// come from the Mac's memory while the NAS is gone.
    public func readFirstBytes(atPath path: String) -> UncachedReadResult {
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
            byteCount: Self.readSize,
            alignment: Self.readSize
        )
        defer { buffer.deallocate() }
        let count = pread(descriptor, buffer.baseAddress, Self.readSize, 0)
        guard count >= 0 else {
            return .failed
        }
        return count > 0 ? .succeeded : .gone
    }
}
