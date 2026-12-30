import Darwin
import Foundation
import ChidoriServices

/// The calls to macOS with which `openedEntry` finds out what is in a place.
///
/// They are a protocol only for the tests: macOS's SMB client answers in ways that no folder on the Mac's own
/// disk does, so `FakeNAS` gives those answers, and what is made of them is the same code.
///
/// A folder is one that `open` has returned. Without one, the name is a whole path. Nothing follows a symlink
/// at the end of it.
protocol NameCalls {
    /// `openat`. The caller has to close what it returns.
    /// - Throws: `FileSystemError.notFound` for `ENOENT`.
    func open(_ name: String, in folder: Int32?) throws -> Int32
    /// `fstat`: what was opened.
    /// - Throws: `FileSystemError.notFound` for `ENOENT`, which says that it is gone by now.
    func entry(of opened: Int32, name: String) throws -> FileEntry
    /// `lstat`, or nil for `ENOENT`.
    func lookUp(_ name: String, in folder: Int32?) throws -> FileEntry?
    func close(_ opened: Int32)
}

extension NameCalls {
    /// A stub: it looks the name up and opens nothing.
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try lookUp(path, in: nil)
    }
}

/// The real calls. They read nothing from a file, so it keeps its times (system invariant S1).
struct SystemNameCalls: NameCalls {
    func open(_ name: String, in folder: Int32?) throws -> Int32 {
        while true {
            // `O_NONBLOCK` keeps opening a FIFO from waiting for a writer.
            let opened = openat(folder ?? AT_FDCWD, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if opened >= 0 {
                // For closing it, not for reading: without this, macOS's SMB client can put off closing a file on
                // the NAS and give the same open file to whoever opens the name next (`smbfs_close` and
                // `smbfs_open` in Apple's source). Here that is the read of the fingerprint, which has to be of
                // the file that is there by then. It can't fail for a file, and this answer is right without it.
                _ = fcntl(opened, F_NOCACHE, 1)
                return opened
            }
            if errno != EINTR { throw Self.error(errno) }
        }
    }

    func entry(of opened: Int32, name: String) throws -> FileEntry {
        var info = stat()
        guard fstat(opened, &info) == 0 else { throw Self.error(errno) }
        return Self.entry(name, info)
    }

    func lookUp(_ name: String, in folder: Int32?) throws -> FileEntry? {
        var info = stat()
        guard fstatat(folder ?? AT_FDCWD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            let code = errno
            guard code != ENOENT else { return nil }
            throw Self.error(code)
        }
        return Self.entry(name, info)
    }

    func close(_ opened: Int32) { _ = Darwin.close(opened) }

    private static func error(_ code: Int32) -> FileSystemError {
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
    }

    private static func entry(_ path: String, _ info: stat) -> FileEntry {
        let kind: FileEntryKind
        switch info.st_mode & S_IFMT {
        case S_IFDIR: kind = .directory
        case S_IFREG: kind = .regularFile
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        return FileEntry(
            name: String(path.split(separator: "/").last ?? ""),
            kind: kind,
            fileSize: kind == .regularFile ? Int64(info.st_size) : nil,
            modifiedAt: LocalFileSystem.modificationTime(of: info)
        )
    }
}
