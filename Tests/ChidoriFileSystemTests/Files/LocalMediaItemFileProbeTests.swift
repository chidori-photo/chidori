import Foundation
import Testing
import ChidoriFileSystem

@Test func localMediaItemFileProbeReportsOnlyRegularFilesPresent() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-file-probe-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let file = directory.appendingPathComponent("photo.jpg")
    try Data([1, 2, 3]).write(to: file)
    let folder = directory.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let link = directory.appendingPathComponent("link.jpg")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let missing = directory.appendingPathComponent("missing.jpg")

    let probe = LocalMediaItemFileProbe()
    #expect(try probe.isPresent(atPath: file.path))
    #expect(try !probe.isPresent(atPath: folder.path))
    #expect(try !probe.isPresent(atPath: link.path))
    #expect(try !probe.isPresent(atPath: missing.path))

    // Non-ENOENT failures (here ENOTDIR under /dev/null) are rethrown rather
    // than reported as a missing file.
    var threw = false
    do {
        _ = try probe.isPresent(atPath: "/dev/null/child")
    } catch {
        threw = true
    }
    #expect(threw)
}
