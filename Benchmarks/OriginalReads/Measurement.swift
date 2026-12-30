import Darwin
import Foundation
import ChidoriDomain
import ChidoriFileSystem
import ChidoriImaging
import ChidoriServices

/// Compares reading by path with what chidori does now: bytes and time per photo.
///
/// The Mac doesn't keep in memory what it writes here, and no file is read twice, so each read
/// comes from the disk or the NAS. Only for "just read", chidori has read the file in the same way
/// right before. What that leaves behind on the Mac, such as content in its memory or a file that
/// the SMB client hasn't closed yet, is then as in the app. 16 files are read at once, as while
/// indexing.
struct Measurement {
    let folder: URL
    let copies: Int
    /// The only photo to measure, or nil for all.
    let photo: String?

    private struct Way {
        let name: String
        var isJustRead = false
        let read: @Sendable (String) -> Bool
    }

    private static let ways = [
        Way(name: "details, by path") { ByPath.details(of: $0) },
        Way(name: "details, chidori") { (try? ChidoriImageDecoder().photoMetadata(atPath: $0)) != nil },
        Way(name: "thumbnail, by path") { ByPath.thumbnail(of: $0) != nil },
        Way(name: "thumbnail, chidori") {
            (try? ChidoriImageDecoder().thumbnailJPEG(
                atPath: $0, kind: .photo, spec: spec, cancellation: ReadCancellation())) != nil
        },
        Way(name: "fingerprint", read: fingerprint),
        // As for a new photo. The time is for both, and for a lookup that indexing does without.
        Way(name: "details, then fingerprint") { path in
            (try? ChidoriImageDecoder().photoMetadata(atPath: path)) != nil && fingerprint(path)
        },
        Way(name: "fingerprint, just read", isJustRead: true, read: fingerprint),
        Way(name: "large photo's file", read: largePhoto),
        Way(name: "large photo's file, just read", isJustRead: true, read: largePhoto),
    ]

    private static let fingerprint: @Sendable (String) -> Bool = { path in
        guard let entry = try? LocalFileSystem().entry(atPath: path),
              let size = entry.fileSize, let time = entry.modifiedAt else { return false }
        return (try? FileContentHasher().quickFingerprint(atPath: path, size: size, modifiedAt: time)) != nil
    }
    private static let largePhoto: @Sendable (String) -> Bool = { path in
        (try? ImageIOLargePhotoLoader().readFile(atPath: path, isCanceled: { false })) != nil
    }

    private static let rounds = 8

    private struct Total {
        var times: [Double] = []
        var wall = 0.0
        var disk: UInt64 = 0
        var network: UInt64 = 0
    }

    func run() async throws {
        print("\(copies) copies of each photo in each way, in \(Self.rounds) rounds\n")
        print("| Photo | Size | Way | Photos per second | One read, median | From the disk | From the network |")
        print("|---|---:|---|---:|---:|---:|---:|")
        for file in try MadeUpFiles.all() where !file.isVideo && photo.map({ $0 == file.name }) != false {
            var totals = Array(repeating: Total(), count: Self.ways.count)
            for round in 0..<Self.rounds {
                // Another one is first in each round.
                for step in Self.ways.indices {
                    let way = (step + round) % Self.ways.count
                    try await measure(Self.ways[way], file, into: &totals[way])
                }
            }
            for (way, total) in zip(Self.ways, totals) {
                let count = Double(total.times.count)
                let median = total.times.sorted()[total.times.count / 2]
                print("| \(file.name) | \(format(Double(file.content.count) / 1e6)) MB | \(way.name)"
                    + " | \(format(count / total.wall)) | \(format(median * 1_000)) ms"
                    + " | \(format(Double(total.disk) / count / 1_024)) KB"
                    + " | \(format(Double(total.network) / count / 1_024)) KB |")
            }
        }
    }

    private func measure(_ way: Way, _ file: MadeUpFile, into total: inout Total) async throws {
        let place = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: place) }
        let paths = try (0..<max(1, copies / Self.rounds)).map { number in
            let path = place.appending(path: "\(number)-\(file.name)").path
            try write(file.content, to: path)
            if way.isJustRead, !way.read(path) { throw Problem(what: "\(way.name) failed") }
            return path
        }
        let reader = NASReader()
        let (disk, network) = (diskBytes(), networkBytes())
        let start = ContinuousClock.now
        try await withThrowingTaskGroup(of: Double.self) { group in
            for path in paths {
                group.addTask {
                    try await reader.read {
                        let start = ContinuousClock.now
                        guard way.read(path) else { throw Problem(what: "\(way.name) failed") }
                        return seconds(ContinuousClock.now - start)
                    }
                }
            }
            for try await time in group { total.times.append(time) }
        }
        total.wall += seconds(ContinuousClock.now - start)
        total.disk += diskBytes() - disk
        total.network += UInt64(networkBytes() &- network)
    }

    /// `F_NOCACHE` keeps the Mac from remembering the content.
    private func write(_ content: Data, to path: String) throws {
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else { throw Problem(what: "can't write") }
        defer { close(file) }
        guard fcntl(file, F_NOCACHE, 1) != -1 else { throw Problem(what: "F_NOCACHE failed") }
        var position = 0
        while position < content.count {
            let count = content.withUnsafeBytes {
                Darwin.write(file, $0.baseAddress! + position, min(4 << 20, content.count - position))
            }
            guard count > 0 else { throw Problem(what: "can't write") }
            position += count
        }
        guard fsync(file) == 0 else { throw Problem(what: "can't write") }
    }
}

private func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }

private func format(_ value: Double) -> String { String(format: value < 100 ? "%.1f" : "%.0f", value) }

/// What this process has read from disks.
private func diskBytes() -> UInt64 {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? info.ri_diskio_bytesread : 0
}

/// What the whole Mac has received, so it is an upper limit. macOS keeps these numbers in 32 bits,
/// so they start again at 0 after 4 GB, and `&+` and `&-` wrap around the same way.
private func networkBytes() -> UInt32 {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return 0 }
    defer { freeifaddrs(list) }
    var total: UInt32 = 0
    var next = list
    while let entry = next?.pointee {
        next = entry.ifa_next
        guard entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
              String(cString: entry.ifa_name).hasPrefix("en"), let data = entry.ifa_data else { continue }
        total = total &+ data.assumingMemoryBound(to: if_data.self).pointee.ifi_ibytes
    }
    return total
}
