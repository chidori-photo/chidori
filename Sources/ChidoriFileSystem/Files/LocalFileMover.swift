import Darwin
import Foundation
import ChidoriDomain
import ChidoriServices

/// Renames one file or folder on a mounted volume with `renameatx_np(RENAME_EXCL)`.
///
/// It opens the named mount and both parent folders, checks that all three belong to that same
/// mounting, and then renames relative to the opened folders. It never replaces a destination,
/// copies a file or writes its contents. Every call starts a thread of its own, because it can
/// block on a stalled NAS; `completion` is called when the system call has really ended.
public struct LocalFileMover: FileMover, Sendable {
    private let work: @Sendable (FileRenameRequest) -> FileRenameOutcome

    public init() {
        self.work = { Self.perform($0) }
    }

    /// A seam for tests: stands in for the rename, so a test can make it hang, and can call
    /// `perform` itself afterwards.
    init(work: @escaping @Sendable (FileRenameRequest) -> FileRenameOutcome) {
        self.work = work
    }

    /// A seam for tests: stands in for reading a descriptor's mounting session, so a test can
    /// make one folder look like it is on another mounting.
    init(sessionOf: @escaping @Sendable (Int32) throws -> UInt64) {
        self.work = { request in
            Self.perform(request, sessionOf: sessionOf)
        }
    }

    public func rename(_ request: FileRenameRequest, whenEnded completion: @escaping @Sendable (FileRenameOutcome) -> Void) {
        let thread = Thread {
            completion(self.work(request))
        }
        thread.name = "chidori.file-mover"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    static func perform(_ request: FileRenameRequest) -> FileRenameOutcome {
        perform(request, sessionOf: Self.sessionFromStatfs)
    }

    private static func perform(
        _ request: FileRenameRequest,
        sessionOf: @escaping @Sendable (Int32) throws -> UInt64
    ) -> FileRenameOutcome {
        do {
            return try renameNow(request, sessionOf: sessionOf)
        } catch let error as FileRenameError {
            return .failed(error)
        } catch {
            return .failed(.ioFailure(EIO))
        }
    }

    /// What it throws comes from before the rename, so nothing was renamed.
    private static func renameNow(
        _ request: FileRenameRequest,
        sessionOf: @escaping @Sendable (Int32) throws -> UInt64
    ) throws -> FileRenameOutcome {
        let from = request.from
        let to = request.to
        guard from.mount.path.utf8.elementsEqual(to.mount.path.utf8) else {
            throw FileRenameError.differentVolume
        }
        guard from.mount.sessionID == to.mount.sessionID else {
            throw FileRenameError.differentMounting
        }
        let (fromParent, fromName) = split(from.path)
        let (toParent, toName) = split(to.path)

        let top = try openMount(from.mount, sessionOf: sessionOf)
        defer { close(top) }
        let fromFolder = try openFolder(fromParent, in: top)
        defer { close(fromFolder) }
        let toFolder = try openFolder(toParent, in: top)
        defer { close(toFolder) }

        // A volume can be mounted inside this one, such as `/dev` in `/`. Neither folder may be
        // on such another mount.
        try requireMounting(of: fromFolder, from.mount, mismatch: .differentVolume, sessionOf: sessionOf)
        try requireMounting(of: toFolder, to.mount, mismatch: .differentVolume, sessionOf: sessionOf)

        // `RENAME_EXCL` refuses to replace a file, folder or link that is already there.
        guard renameatx_np(fromFolder, fromName, toFolder, toName, UInt32(RENAME_EXCL)) == 0 else {
            return outcome(ofFailedRename: errno)
        }
        return .renamed
    }

    /// Only an error that clearly refuses the rename means that nothing happened. After any other
    /// one, such as a lost connection, the NAS may have done it.
    static func outcome(ofFailedRename code: Int32) -> FileRenameOutcome {
        let error = Self.error(code)
        switch error {
        case .unavailable:
            return .unclear(error)
        case .ioFailure where ![EINVAL, ENAMETOOLONG, EROFS].contains(code):
            return .unclear(error)
        default:
            return .failed(error)
        }
    }

    private static func openMount(
        _ mount: VolumeMount,
        sessionOf: @escaping @Sendable (Int32) throws -> UInt64
    ) throws -> Int32 {
        let descriptor = open(mount.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            switch code {
            case ENOENT, ENOTDIR:
                // The volume isn't mounted at this place anymore.
                throw FileRenameError.differentMounting
            case EACCES, EPERM:
                throw FileRenameError.permissionDenied
            case ENOTCONN, ETIMEDOUT:
                throw FileRenameError.unavailable
            default:
                throw FileRenameError.ioFailure(code)
            }
        }
        do {
            try requireMounting(of: descriptor, mount, mismatch: .differentMounting, sessionOf: sessionOf)
        } catch {
            close(descriptor)
            throw error
        }
        return descriptor
    }

    private static func openFolder(_ parent: String, in top: Int32) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
        let descriptor = parent.isEmpty
            ? openat(top, ".", flags)
            : openat(top, parent, flags)
        guard descriptor >= 0 else {
            throw Self.error(errno)
        }
        return descriptor
    }

    private static func requireMounting(
        of descriptor: Int32,
        _ mount: VolumeMount,
        mismatch: FileRenameError,
        sessionOf: @escaping @Sendable (Int32) throws -> UInt64
    ) throws {
        guard try sessionOf(descriptor) == mount.sessionID else {
            throw mismatch
        }
    }

    private static func sessionFromStatfs(_ descriptor: Int32) throws -> UInt64 {
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else {
            throw Self.error(errno)
        }
        return SystemVolumeConnection.sessionID(of: info)
    }

    /// Splits a relative path into the folder above it and its last name. The folder of a path
    /// directly at the top is empty and means the top itself.
    private static func split(_ path: RelativePath) -> (parent: String, name: String) {
        let bytes = Array(path.displayPath.utf8)
        guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")) else {
            return ("", path.displayPath)
        }
        let parent = String(decoding: bytes[..<slash], as: UTF8.self)
        let name = String(decoding: bytes[bytes.index(after: slash)...], as: UTF8.self)
        return (parent, name)
    }

    private static func error(_ code: Int32) -> FileRenameError {
        switch code {
        case ENOENT:
            return .notFound
        case EEXIST:
            return .alreadyExists
        case ENOTDIR, ELOOP:
            return .notDirectory
        case EACCES, EPERM:
            return .permissionDenied
        case ENOTCONN, ETIMEDOUT:
            return .unavailable
        case EXDEV:
            return .differentVolume
        case ENOTSUP:
            return .notSupported
        default:
            return .ioFailure(code)
        }
    }
}
