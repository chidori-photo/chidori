import Darwin
import Foundation

/// What the Mac keeps of a file in its memory, so that reading it again is faster.
///
/// It maps the file (`mmap`), which makes it appear as memory without reading it. Only for files
/// on the Mac: on the NAS, that would set the status time of an original (system invariant S1).
public enum MacMemory {
    /// Lets the Mac forget the file, as if nobody had read or written it since it started.
    public static func forget(fileAtPath path: String) throws {
        try withMapping(of: path) { memory, size in
            // Only what is on the disk already can be thrown away.
            guard msync(memory, size, MS_SYNC) == 0, msync(memory, size, MS_INVALIDATE) == 0 else {
                throw error()
            }
        }
    }

    /// How many of the file's memory pages are there.
    public static func pages(ofFileAtPath path: String) throws -> Int {
        try withMapping(of: path) { memory, size in
            var answers = [CChar](repeating: 0, count: (size + Int(getpagesize()) - 1) / Int(getpagesize()))
            guard mincore(memory, size, &answers) == 0 else {
                throw error()
            }
            return answers.count { Int32($0) & MINCORE_INCORE != 0 }
        }
    }

    private static func withMapping<Result>(
        of path: String, _ body: (UnsafeMutableRawPointer, Int) throws -> Result
    ) throws -> Result {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else {
            throw error()
        }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0,
              let memory = mmap(nil, Int(info.st_size), PROT_READ, MAP_SHARED, file, 0), memory != MAP_FAILED else {
            throw error()
        }
        defer { munmap(memory, Int(info.st_size)) }
        return try body(memory, Int(info.st_size))
    }

    private static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
