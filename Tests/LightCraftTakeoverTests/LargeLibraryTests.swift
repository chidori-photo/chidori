// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import Foundation
import Testing
@testable import LightCraftTakeover

/// The real library has gigabytes, most of them edits of photos.
///
/// The program runs on its own, because the other tests also use memory. `time -l` says how much
/// it needed at most, without the pages of the mapped file, which macOS can drop at any time.
@Test func aLibraryOf300MBNeedsLittleMemory() throws {
    let test = try TestLibrary(.snapshot)
    let count = 1_000
    try makeLibrary(test, photoCount: count, editBytes: 300_000)

    let products = Bundle.module.bundleURL.pathComponents.indices.reversed().lazy
        .map { Bundle.module.bundleURL.pathComponents.prefix($0).joined(separator: "/") + "/ReadLightCraft" }
    let program = try #require(products.first { FileManager.default.isExecutableFile(atPath: $0) })
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/time")
    process.arguments = ["-l", program, test.library.path, test.copy.path]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    // Little enough for the pipe, so the program never waits for this.
    let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    process.waitUntilExit()

    #expect(process.terminationStatus == 0, "\(text)")
    #expect(text.contains("photos: \(count), with keywords: \(count)"), "\(text)")
    #expect(text.contains("with stars, which aren't taken over: 250"), "\(text)")
    let peak = try #require(text.firstMatch(of: /(\d+)\s+peak memory footprint/).flatMap { Int($0.1) }, "\(text)")
    #expect(peak < 50_000_000, "\(text)")
}

/// Photo by photo, so that this test doesn't need the memory itself. All are in one segment, which is
/// larger than LightCraft makes them, and the log changes each.
private func makeLibrary(_ test: TestLibrary, photoCount: Int, editBytes: Int) throws {
    let file = try test.library.appending(path: test.segmentName())
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.write(contentsOf: Data(#"{"format":"lightcraft-catalog-segment","version":15,"photos":{"#.utf8))
    let edits = String(repeating: "A", count: editBytes)
    for id in 1...photoCount {
        let photo = """
            \(id == 1 ? "" : ",")"\(id)":{"id":\(id),"source":{"type":"file","path":"/tmp/photos/\(id).jpg"},"file_name":"\(id).jpg",\
            "format":"JPEG","width":40,"height":30,"file_size":1000,"imported":"2026-12-27T02:28:36",\
            "meta":{"keywords":["Places|Italy|\(id % 50)"]},"develop":{"masks":[{"data":"\(edits)"}]}}
            """
        try handle.write(contentsOf: Data(photo.utf8))
    }
    try handle.write(contentsOf: Data("}}\n".utf8))
    let size = try Data(contentsOf: file, options: .alwaysMapped)
    try test.change("catalog.snap") { root in
        let segment = try member(["segments", "0"], of: root)
        segment["photos"] = photoCount
        segment["bytes"] = size.count
        segment["crc"] = size.withUnsafeBytes(crc32)
        root["photos"] = photoCount
        try member(["catalog"], of: root)["next_photo"] = photoCount + 1
    }
    try test.writeLog((1...photoCount).map { #"{"op":"setRating","id":\#($0),"rating":\#($0 % 4 == 0 ? 5 : 0)}"# })
}
