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
    #expect(try sourceFiles(containing: mapsFiles) == exceptions)
}

/// The files of the app whose code has any of these regular expressions in a line, without comments.
func sourceFiles(containing expressions: [String]) throws -> [String] {
    let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let sources = tests.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
    let paths = try FileManager.default.subpathsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }
    try #require(paths.contains("ChidoriImaging/Metadata/ImageIOPhotoMetadataReader.swift"))
    // Swift's own word boundary sees "Darwin.mmap" as one word.
    let patterns = try expressions.map { try Regex($0).wordBoundaryKind(.simple) }
    return try paths.filter { path in
        let text = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
        let code = text.split(separator: "\n").filter { !$0.drop { $0 == " " }.hasPrefix("//") }
        return code.contains { line in patterns.contains { line.firstMatch(of: $0) != nil } }
    }.sorted()
}
