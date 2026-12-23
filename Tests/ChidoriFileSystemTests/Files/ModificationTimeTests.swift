// Covers comparing modification times in
// features/indexing/missing-files-and-folders.feature.
import Darwin
import Foundation
import Testing
import ChidoriFileSystem

/// Catalogs hold times from listings, so a lookup must round the same way.
@Test func lookupsAndListingsReportTheSameModificationTime() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-times-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let nanoseconds = [0, 1, 499_999, 500_000, 500_001, 600_000, 1_500_000, 999_400_000, 999_500_000, 999_999_999]
    for (index, seconds) in [1_700_000_000, 1_234_567_891, 1, -2].enumerated() {
        for nanosecond in nanoseconds {
            let path = directory.appendingPathComponent("\(index)-\(nanosecond).jpg").path
            #expect(FileManager.default.createFile(atPath: path, contents: Data([1])))
            let time = timespec(tv_sec: seconds, tv_nsec: nanosecond)
            #expect(utimensat(AT_FDCWD, path, [time, time], 0) == 0)
        }
    }

    let fileSystem = LocalFileSystem()
    let listed = try fileSystem.listDirectory(atPath: directory.path)
    #expect(listed.count == 40)
    for entry in listed {
        let found = try fileSystem.entry(atPath: directory.path + "/" + entry.name)
        #expect(found == entry)
    }
}
