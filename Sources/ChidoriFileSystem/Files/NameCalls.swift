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
    /// `FileSystem.openedEntry`. What it rests on is in docs/benchmarks/folder-times.md, "What opening says".
    ///
    /// If the path can't be opened, it is opened again one name after the other from the volume's folder,
    /// because the Mac can go on saying for a while that a folder in it isn't there. Only the name that is
    /// opened itself is never answered from memory. That costs up to a round trip for each name, so it is done
    /// only then.
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        do {
            if let entry = try opened(path, in: nil) { return entry }
            // By bytes, because a letter's accent at the start of a name would make one character with the slash.
            func names(_ path: String) -> [String] {
                path.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
            }
            var folders = names(path).dropFirst(names(mountPath).count)
            guard let name = folders.popLast() else { throw FileSystemError.notFound }
            // An error if that isn't there: then the volume is gone, not the photo.
            var folder = try open(mountPath, in: nil)
            // Closes the one that `folder` is by then.
            defer { close(folder) }
            for name in folders {
                guard let next = try nilIfNotFound({ try open(name, in: folder) }) else {
                    return try nothing(at: name, in: folder)
                }
                close(folder)
                folder = next
            }
            return try opened(name, in: folder) ?? nothing(at: name, in: folder)
        } catch FileSystemError.ioFailure(ELOOP) {
            // A symlink, at the end or in place of a folder. It can't be opened without following it.
            return try lookUp(path, in: nil)
        }
    }

    /// Opens a name and asks what it opened, or returns nil if one of the two says that nothing is there. If
    /// the Mac knows a folder, it opens it without asking the NAS, so only the second one says that it is gone.
    private func opened(_ name: String, in folder: Int32?) throws -> FileEntry? {
        try nilIfNotFound {
            let opened = try open(name, in: folder)
            defer { close(opened) }
            return try entry(of: opened, name: name)
        }
    }

    /// Returns nil if looking the name up says too that nothing is there. While macOS's SMB client opens a name
    /// that it doesn't know, it says `ENOENT` for every error, also if the NAS refuses to answer. The name that
    /// is gone is always one of those, so opening the names one after the other doesn't help. `lstat` gives the
    /// real error.
    private func nothing(at name: String, in folder: Int32) throws -> FileEntry? {
        guard try lookUp(name, in: folder) == nil else {
            // One of the two answers is old, or it has just come.
            throw FileSystemError.ioFailure(EAGAIN)
        }
        return nil
    }

    private func nilIfNotFound<Value>(_ action: () throws -> Value) throws -> Value? {
        do { return try action() } catch FileSystemError.notFound { return nil }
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
