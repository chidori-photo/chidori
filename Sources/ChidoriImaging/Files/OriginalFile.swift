import Darwin
import ChidoriServices

/// An original that is open for reading. It closes the file once nobody uses it anymore.
///
/// It reads with `pread` and never maps the file into memory. That would make the NAS set the
/// file's status time (system invariant S1), and an outage would end the app with a signal
/// instead of an error. For the same reason nothing here gives ImageIO a path.
///
/// It reads past the Mac's memory (`F_NOCACHE`). That can still have the content of an earlier
/// photo for one that took its place with the same size and time (docs/benchmarks/folder-times.md).
/// Its details or thumbnail would then be kept for the new one.
final class OriginalFile {
    enum Failure: Error, Equatable {
        /// A folder, a pipe or something else without content of its own.
        case notRegular
        /// Someone wrote to the file after it was opened.
        case changed
        /// What macOS answered, as an `errno`.
        case system(Int32)
    }

    /// How much to read before asking again whether the photo is still needed. Most photos take
    /// one or two parts, so that round trips to the NAS hardly count
    /// (docs/benchmarks/large-photos.md).
    static let partSize = 4 << 20

    let size: Int
    private let descriptor: Int32
    private let modifiedAt: timespec

    /// What it said about itself when it was opened. Nil if its time doesn't fit into the catalog.
    ///
    /// Unlike a look at its path, that is never an old answer of the Mac (docs/benchmarks/folder-times.md).
    var seenFile: PictureSource.SeenFile? {
        FileTime.milliseconds(modifiedAt).map { PictureSource.SeenFile(size: Int64(size), modifiedAt: $0) }
    }

    init(path: String) throws(Failure) {
        // `O_NOFOLLOW` refuses symlinks, which chidori never follows, and `O_NONBLOCK` keeps
        // opening a FIFO from waiting for a writer.
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw .system(errno)
        }
        do throws(Failure) {
            let info = try Self.facts(of: descriptor)
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw .notRegular
            }
            guard fcntl(descriptor, F_NOCACHE, 1) != -1 else {
                throw .system(errno)
            }
            size = Int(info.st_size)
            modifiedAt = info.st_mtimespec
            self.descriptor = descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    deinit {
        close(descriptor)
    }

    /// Fills `memory` with what the file has from `offset` on.
    ///
    /// - Returns: How many bytes there were. Fewer than asked for means that the file ends there.
    /// - Throws: `Failure`, or `CancellationError` once `isCanceled` says so.
    func read(into memory: UnsafeMutableRawBufferPointer, from offset: Int, isCanceled: () -> Bool) throws -> Int {
        var position = 0
        while position < memory.count {
            guard !isCanceled() else {
                throw CancellationError()
            }
            let part = UnsafeMutableRawBufferPointer(rebasing: memory[position...].prefix(Self.partSize))
            let count = pread(descriptor, part.baseAddress, part.count, off_t(offset + position))
            if count < 0, errno == EINTR {
                continue
            }
            guard count >= 0 else {
                throw Failure.system(errno)
            }
            guard count > 0 else {
                break
            }
            position += count
        }
        return position
    }

    /// Makes sure that nobody wrote to the file since it was opened. What was read could be a mix
    /// of two photos then. A file that took its name meanwhile doesn't matter: this one stays open.
    func requireUnchanged() throws(Failure) {
        let info = try Self.facts(of: descriptor)
        guard info.st_size == size, info.st_mtimespec.tv_sec == modifiedAt.tv_sec,
              info.st_mtimespec.tv_nsec == modifiedAt.tv_nsec else {
            throw .changed
        }
    }

    private static func facts(of descriptor: Int32) throws(Failure) -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw .system(errno)
        }
        return info
    }
}
