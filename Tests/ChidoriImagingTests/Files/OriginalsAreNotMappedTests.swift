// Covers features/indexing/unchanged-status-time.feature.
import Foundation
import Testing

/// Whatever maps a file into memory, or may do so when it gets a file's path. On the NAS that
/// sets the file's status time (system invariant S1). A test can't see that on the Mac's own
/// disk, so this one reads the code instead. Give ImageIO bytes: see `PartlyReadPhoto`.
private let mapsFiles = [
    #"\bmmap\("#, #"\.(mappedIfSafe|alwaysMapped|mappedRead|dataReadingMapped)"#,
    "CGImageSourceCreateWithURL", #"CGDataProvider\((url|filename):"#,
    #"\b(CIImage|NSImage)\((contentsOf|contentsOfFile|byReferencing|byReferencingFile):"#,
    #"import (AVFoundation|AVKit|QuickLook\w*|Quartz)\b"#, #"\bAV(URL)?Asset\b"#,
]

/// The files that may do so, because what they map is never an original.
private let exceptions = [
    // The copies of the catalog in the backup folder.
    "ChidoriFileSystem/Backups/SystemBackupFileStore.swift",
]

@Test func noCodeOfTheAppMapsAnOriginal() throws {
    let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let sources = tests.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
    let paths = try FileManager.default.subpathsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }
    #expect(paths.contains("ChidoriImaging/Metadata/ImageIOPhotoMetadataReader.swift"))
    let patterns = try mapsFiles.map { try Regex($0) }

    var found: [String] = []
    for path in paths {
        let text = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
        // Comments may name them.
        let code = text.split(separator: "\n").filter { !$0.drop { $0 == " " }.hasPrefix("//") }
        if code.contains(where: { line in patterns.contains { line.firstMatch(of: $0) != nil } }) {
            found.append(path)
        }
    }
    #expect(found.sorted() == exceptions)
}
