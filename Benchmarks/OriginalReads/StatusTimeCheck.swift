import Darwin
import Foundation
import ChidoriDomain
import ChidoriFileSystem
import ChidoriImaging
import ChidoriServices

let spec = ThumbnailSpec.current

/// Opens made-up files in each way that chidori knows, and says for which of them the status time
/// changed. Each way has files of its own.
struct StatusTimeCheck {
    let folder: URL
    /// A shell command that prints a line for each file, with its status time and path, as the NAS
    /// or a second connection sees them. The Mac that reads may remember an old time. In it, RUN
    /// stands for the name of the folder with the files.
    let look: String?

    /// How long the NAS and the Mac may take to notice a change.
    private static let pause: UInt32 = 5

    private struct Access: Sendable {
        let name: String
        /// Whether chidori does this. The others show that the check would notice a change.
        var isOfChidori = true
        /// Whether this changes the status time everywhere, so that a wrong command is noticed.
        var isRealChange = false
        var kind: MediaKind?
        /// Throws an error if it didn't read the file.
        let read: @Sendable (String) throws -> Void
    }

    private static let accesses: [Access] = [
        Access(name: "nothing") { _ in },
        Access(name: "folder listing") { path in
            let folder = (path as NSString).deletingLastPathComponent
            guard try !LocalFileSystem().listDirectory(atPath: folder).isEmpty else { throw Problem(what: "empty") }
        },
        Access(name: "lookup of one name") { path in _ = try entry(path) },
        Access(name: "opening without reading") { path in
            let folder = (path as NSString).deletingLastPathComponent
            guard try LocalFileSystem().openedEntry(atPath: path, onVolumeAt: folder) != nil else {
                throw Problem(what: "it is gone")
            }
        },
        Access(name: "connection check") { path in
            guard SystemVolumeConnection().readFirstBytes(atPath: path) == .succeeded else {
                throw Problem(what: "no answer")
            }
        },
        Access(name: "fingerprint") { path in
            let entry = try entry(path)
            guard let size = entry.fileSize, let modifiedAt = entry.modifiedAt else { throw Problem(what: "no size") }
            _ = try FileContentHasher().quickFingerprint(atPath: path, size: size, modifiedAt: modifiedAt)
        },
        Access(name: "details of a photo", kind: .photo) { path in
            _ = try ChidoriImageDecoder().photoMetadata(atPath: path)
        },
        Access(name: "details of a video (ffprobe)", kind: .video) { path in
            _ = try ChidoriImageDecoder().videoMetadata(atPath: path, cancellation: ReadCancellation())
        },
        Access(name: "thumbnail of a photo", kind: .photo) { try thumbnail($0, .photo) },
        Access(name: "thumbnail of a video (ffmpeg)", kind: .video) { try thumbnail($0, .video) },
        Access(name: "large photo", kind: .photo) { path in
            let loader = ImageIOLargePhotoLoader()
            _ = try loader.decode(loader.readFile(atPath: path) { false }.data, at: .full)
        },
        Access(name: "ImageIO by path, details", isOfChidori: false, kind: .photo) { path in
            guard ByPath.details(of: path) else { throw Problem(what: "no details") }
        },
        Access(name: "ImageIO by path, thumbnail", isOfChidori: false, kind: .photo) { path in
            guard ByPath.thumbnail(of: path) != nil else { throw Problem(what: "no thumbnail") }
        },
        Access(name: "read-only mmap", isOfChidori: false) { path in
            let file = open(path, O_RDONLY)
            guard file >= 0 else { throw Problem(what: "can't open it") }
            defer { close(file) }
            guard let memory = mmap(nil, 16_384, PROT_READ, MAP_PRIVATE, file, 0), memory != MAP_FAILED else {
                throw Problem(what: "can't map it")
            }
            // `volatile` in C: this makes sure that the byte is really read.
            withExtendedLifetime(memory.load(as: UInt8.self)) {}
            munmap(memory, 16_384)
        },
        Access(name: "other permissions", isOfChidori: false, isRealChange: true) { path in
            guard chmod(path, 0o600) == 0 else { throw Problem(what: "can't change them") }
        },
    ]

    private static func entry(_ path: String) throws -> FileEntry {
        guard let entry = try LocalFileSystem().entry(atPath: path) else { throw Problem(what: "it is gone") }
        return entry
    }

    private static func thumbnail(_ path: String, _ kind: MediaKind) throws {
        _ = try ChidoriImageDecoder().thumbnailJPEG(
            atPath: path, kind: kind, spec: spec, cancellation: ReadCancellation())
    }

    enum Result: Int32 {
        case passed = 0, failed = 1
        /// Mapping a file changes nothing in this folder, so nothing was shown.
        case notShown = 3
    }

    func run() throws -> Result {
        let files = try MadeUpFiles.all()
        var paths: [[String]] = []
        for (number, access) in Self.accesses.enumerated() {
            let place = folder.appending(path: "\(number)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
            let suitable = files.filter { access.kind == nil || $0.isVideo == (access.kind == .video) }
            paths.append(try suitable.map { file in
                let url = place.appending(path: file.name)
                try file.content.write(to: url)
                return url.path
            })
        }
        print("Made \(paths.joined().count) files. Waiting until their times stay the same.")
        var before = try times()
        while true {
            sleep(Self.pause)
            let now = try times()
            if now == before { break }
            before = now
        }
        guard paths.joined().allSatisfy({ before[key($0)] != nil }) else {
            throw Problem(what: "the command doesn't show all files, with a time and a path in each line")
        }

        var isRead = true
        for (access, paths) in zip(Self.accesses, paths) {
            for path in paths {
                do {
                    try access.read(path)
                } catch {
                    isRead = false
                    print("\(access.name): couldn't read \((path as NSString).lastPathComponent) (\(error))")
                }
            }
        }
        sleep(Self.pause)
        let after = try times()

        var isUnchanged = true
        var isNoticed = false
        print("\nStatus time, as \(look == nil ? "this Mac" : "the command") sees it:")
        for (access, paths) in zip(Self.accesses, paths) {
            let changed = paths.filter { before[key($0)] != after[key($0)] }
            let names = changed.map { ($0 as NSString).pathExtension }.joined(separator: " ")
            let result = paths.isEmpty ? "no file"
                : changed.isEmpty ? "same for \(paths.count)" : "CHANGED for \(changed.count) of \(paths.count): \(names)"
            print("  \(access.isOfChidori ? "chidori" : "control")  \(access.name): \(result)")
            if let example = changed.first ?? paths.first {
                print("             \(before[key(example)] ?? "?") -> \(after[key(example)] ?? "?")")
            }
            if access.isOfChidori {
                isUnchanged = isUnchanged && changed.isEmpty
            } else if access.isRealChange {
                guard changed.count == paths.count else { throw Problem(what: "a real change wasn't noticed") }
            } else {
                isNoticed = isNoticed || !changed.isEmpty
            }
        }
        guard isUnchanged, isRead else {
            print("\nFAILED")
            return .failed
        }
        print(isNoticed
            ? "\nPASSED: chidori left all status times alone."
            : "\nNOT SHOWN: mapping a file changes nothing here either. Choose a folder on the NAS.")
        return isNoticed ? .passed : .notShown
    }

    /// The number of the access and the name of the file, which are the same wherever the NAS or
    /// a second connection has the folder.
    private func key(_ path: String) -> String {
        path.split(separator: "/").suffix(2).joined(separator: "/")
    }

    private func times() throws -> [String: String] {
        guard let look else {
            let paths = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.contains("/") }
            return try Dictionary(uniqueKeysWithValues: paths.map { path in
                var info = stat()
                guard lstat(folder.appending(path: path).path, &info) == 0 else { throw Problem(what: "no times") }
                return (path, "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)")
            })
        }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", look.replacingOccurrences(of: "RUN", with: folder.lastPathComponent)]
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem(what: "the command failed") }
        return Dictionary(text.split(separator: "\n").compactMap { line in
            guard let space = line.lastIndex(of: " ") else { return nil }
            return (key(String(line[line.index(after: space)...])), String(line[..<space]))
        }, uniquingKeysWith: { $1 })
    }
}
