// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import Foundation
import Testing
@testable import LightCraftTakeover

/// The real library has gigabytes, most of them edits of photos.
///
/// The program runs on its own, because the other tests also use memory. `time -l` says how much
/// it needed at most, without the pages of the mapped file, which macOS can drop at any time.
@Test func aLibraryOf300MBNeedsLittleMemory() throws {
    let test = try TestLibrary(.oneFile)
    let count = 1_000
    try makeLibrary(test.library.appending(path: "catalog.snap"), photoCount: count, editBytes: 300_000)
    try test.write("", to: "catalog.log")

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

/// Photo by photo, so that this test doesn't need the memory itself.
private func makeLibrary(_ file: URL, photoCount: Int, editBytes: Int) throws {
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.write(contentsOf: Data(#"{"format":"lightcraft-catalog","version":33,"seq":1,"catalog":{"photos":{"#.utf8))
    let edits = String(repeating: "A", count: editBytes)
    for id in 1...photoCount {
        let photo = """
            \(id == 1 ? "" : ",")"\(id)":{"id":\(id),"source":{"type":"file","path":"/tmp/photos/\(id).jpg"},"file_name":"\(id).jpg",\
            "kind":"image","format":"JPEG","width":40,"height":30,"file_size":1000,"captured":null,"imported":"2026-12-27T02:28:36",\
            "meta":{"camera":"","lens":"","focal_mm":null,"aperture":null,"shutter":"","iso":null,"location":"","city":"",\
            "state":"","country":"","gps":null,"title":"","caption":"","alt_text":"","extended_description":"","copyright":"",\
            "creator":"","keywords":["Places|Italy|\(id % 50)"]},"rating":\(id % 4 == 0 ? 5 : 0),"flag":"none","label":null,\
            "develop":{"masks":[{"data":"\(edits)"}]},"edited":null,"versions":[],"history":[],"deleted":false,"duration":null,\
            "as_shot_wb":null}
            """
        try handle.write(contentsOf: Data(photo.utf8))
    }
    try handle.write(contentsOf: Data("},\"albums\":{},\"next_photo\":\(photoCount + 1),\"next_album\":1,\"next_stack\":1}}\n".utf8))
}
