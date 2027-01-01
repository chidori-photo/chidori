// Covers features/indexing/unchanged-status-time.feature, and reading past the Mac's memory in
// features/indexing/quick-content-hash.feature.
import Darwin
import Foundation
import ImageIO
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriImaging

/// How much of a photo is read, and what happens when that goes wrong. That the result is the
/// same as for the whole file is in SameAsByPathTests.swift.
struct PartlyReadPhotoTests {
    private let firstPart = PartlyReadPhoto.firstPart

    @Test func detailsAtTheStartNeedOnlyTheFirstPart() throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            let photo = try PartlyReadPhoto(path: file.path)
            #expect(try photo.look(width) == 1_000)
            #expect(photo.bytesRead == firstPart)
        }
    }

    @Test func detailsAtTheEndNeedLittleMore() throws {
        try withFile(PhotoFile.webP.content()) { file in
            let photo = try PartlyReadPhoto(path: file.path)
            #expect(try photo.look(orientation) == 6)
            #expect(photo.bytesRead > firstPart)
            #expect(photo.bytesRead < 3 * firstPart)
            #expect(photo.fileSize > 4 * firstPart)
        }
    }

    /// The preview is all that a thumbnail needs, so the rest of the file may be missing.
    @Test func thumbnailComesFromThePreviewInTheFirstPart() throws {
        let content = try PhotoFile.jpegWithPreview.content()
        func thumbnail(of content: Data) throws -> Data {
            try withFile(content) { file in
                try ChidoriImageDecoder().thumbnailJPEG(
                    atPath: file.path, kind: .photo, spec: .current, cancellation: ReadCancellation()).data
            }
        }
        #expect(try thumbnail(of: content) == thumbnail(of: content.prefix(firstPart)))
        try withFile(content) { file in
            let photo = try PartlyReadPhoto(path: file.path)
            #expect(try photo.look { source in
                source.flatMap {
                    CGImageSourceCreateThumbnailAtIndex(
                        $0, 0, [kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary)
                }?.width
            } == 160)
            #expect(photo.bytesRead == firstPart)
        }
    }

    /// GIF needs all of the file for its details, because ImageIO counts the pictures in it.
    @Test func photoThatIsNeededCompletelyTakesFewRounds() throws {
        let gif = try #require(PhotoFile.all.first { $0.testDescription == "animated GIF" })
        try withFile(gif.content()) { file in
            let photo = try PartlyReadPhoto(path: file.path)
            var looks = 0
            // ImageIO turned its pixels when it wrote it.
            #expect(try photo.look { looks += 1; return width($0) } == 800)
            #expect(photo.isComplete)
            // 128 KB more at first, and then four times as much each time.
            #expect((2...5).contains(looks), "\(looks) for \(photo.fileSize) bytes")
        }
    }

    /// After such a long time, macOS may have taken pages back, and doesn't say so.
    @Test func longLookOnlyCountsWithTheWholeFile() throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            let photo = try PartlyReadPhoto(path: file.path, longestLook: .zero)
            var looks = 0
            #expect(try photo.look { looks += 1; return width($0) } == 1_000)
            #expect(looks == 2)
            #expect(photo.isComplete)
        }
    }

    // MARK: - Limits

    /// The file takes no room on the disk: nothing was ever written behind its start.
    @Test func onlyWhatIsNeededIsReadOfAHugeFile() throws {
        try withFile(PhotoFile.jpegWithPreview.content().prefix(firstPart)) { file in
            try #require(truncate(file.path, off_t(PartlyReadPhoto.maxFileSize)) == 0)
            let photo = try PartlyReadPhoto(path: file.path)
            #expect(try photo.look(width) == 1_000)
            #expect(photo.bytesRead == firstPart)

            try #require(truncate(file.path, off_t(PartlyReadPhoto.maxFileSize + 1)) == 0)
            #expect(throws: PartlyReadPhoto.Failure.tooLarge) { try PartlyReadPhoto(path: file.path) }
            expectUnreadable(file.path, asThumbnail: LargePhotoError.tooLarge)
        }
    }

    /// Loupe view stops at 256 MB, but a scan or a layered file above that has a thumbnail.
    @Test func aPhotoAboveTheLimitOfLoupeViewIsReadCompletelyIfNeeded() throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            try #require(truncate(file.path, off_t(ImageIOLargePhotoLoader.maxFileSize + 1)) == 0)
            let photo = try PartlyReadPhoto(path: file.path)
            try photo.readAll()
            #expect(photo.isComplete)
        }
    }

    /// What ImageIO needs comes first. Reading ahead only uses what the limit leaves.
    @Test func limitCountsAllThatIsRead() throws {
        try withFile(PhotoFile.webP.content()) { file in
            let limit = firstPart + 40_000
            let photo = try PartlyReadPhoto(path: file.path, maxBytesRead: limit)
            #expect(try photo.look(orientation) == 6)
            #expect(photo.bytesRead <= limit)
            #expect(throws: PartlyReadPhoto.Failure.tooLarge) { try photo.readAll() }

            let other = try PartlyReadPhoto(path: file.path, maxBytesRead: firstPart)
            #expect(throws: PartlyReadPhoto.Failure.tooLarge) { try other.look(orientation) }
        }
        // The description of each page comes after its picture, so there is much behind the first.
        let pages = try #require(PhotoFile.all.first { $0.testDescription == "TIFF with pages" })
        try withFile(pages.content()) { file in
            let limit = firstPart + 16 * Int(getpagesize())
            let photo = try PartlyReadPhoto(path: file.path, maxBytesRead: limit)
            #expect(try photo.look(width) == 1_000)
            #expect(photo.bytesRead <= limit)
        }
    }

    @Test func whatIsNoFileWithContentIsUnreadable() throws {
        try withFile(Data()) { file in
            // As in Loupe view.
            expectUnreadable(file.path, asThumbnail: LargePhotoError.damaged)
            expectUnreadable(file.deletingLastPathComponent().path)
            expectUnreadable(file.path + ".gone")
            let link = file.path + ".link"
            try #require(symlink(file.path, link) == 0)
            expectUnreadable(link)
            // Opening a pipe the usual way would wait for somebody who writes into it.
            let pipe = file.path + ".pipe"
            try #require(mkfifo(pipe, 0o600) == 0)
            expectUnreadable(pipe)
        }
    }

    // MARK: - Changes while reading

    @Test func fileThatBecomesShorterIsNoPhoto() throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            let photo = try PartlyReadPhoto(path: file.path)
            try #require(truncate(file.path, off_t(2 * firstPart)) == 0)
            #expect(throws: OriginalFile.Failure.changed) { try photo.readAll() }
        }
    }

    /// Each of them alone gives a change away.
    @Test(arguments: [(0, 1, 0), (0, 0, 1), (1, 0, 0)])
    func fileThatIsWrittenToWhileItIsReadIsNoPhoto(bytes: Int, seconds: Int, nanoseconds: Int) throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            func setTime(seconds: Int, nanoseconds: Int) {
                let time = timespec(tv_sec: 1_000 + seconds, tv_nsec: 5_000 + nanoseconds)
                #expect(utimensat(AT_FDCWD, file.path, [time, time], 0) == 0)
            }
            setTime(seconds: 0, nanoseconds: 0)
            let photo = try PartlyReadPhoto(path: file.path)
            try photo.readAll()
            #expect(try photo.look(width) == 1_000)
            #expect(throws: OriginalFile.Failure.changed) {
                try photo.look { _ in
                    #expect(truncate(file.path, off_t(photo.fileSize + bytes)) == 0)
                    setTime(seconds: seconds, nanoseconds: nanoseconds)
                }
            }
        }
    }

    @Test func fileThatIsReplacedIsReadToItsEnd() throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            let photo = try PartlyReadPhoto(path: file.path)
            let other = file.appendingPathExtension("new")
            try Data("not a photo".utf8).write(to: other)
            try #require(rename(other.path, file.path) == 0)
            try photo.readAll()
            #expect(try photo.look(width) == 1_000)
        }
    }

    // MARK: - Canceling

    @Test func canceledPhotoIsNotReadFurther() throws {
        // More than two parts. The start is that of a photo.
        let content = try PhotoFile.jpeg.content()
        try withFile(content + Data(repeating: 1, count: 2 * OriginalFile.partSize)) { file in
            var questions = 0
            var limit = 1
            func photo() throws -> PartlyReadPhoto {
                questions = 0
                return try PartlyReadPhoto(path: file.path) {
                    questions += 1
                    return questions > limit
                }
            }
            // Before the first part.
            #expect(throws: CancellationError.self) { try photo() }
            // Between two parts of the rest.
            limit = 3
            let started = try photo()
            #expect(throws: CancellationError.self) { try started.readAll() }
            #expect(questions == 4)
            #expect(!started.isComplete)
            // Before ImageIO gets it.
            limit = 2
            let read = try photo()
            #expect(throws: CancellationError.self) { try read.look { _ in Issue.record("It was canceled") } }
        }
    }

    @Test func canceledThumbnailIsNoDamagedPhoto() throws {
        try withFile(PhotoFile.jpeg.content()) { file in
            let cancellation = ReadCancellation()
            cancellation.cancel()
            #expect(throws: CancellationError.self) {
                try ImageIOThumbnailGenerator().thumbnailJPEG(
                    atPath: file.path, spec: .current, cancellation: cancellation)
            }
        }
    }

    // MARK: - Past the Mac's memory

    /// The Mac's memory can still have the content of a photo that another one with the same size
    /// and time has replaced. That only happens on the NAS. What shows here as well is whether
    /// reading uses that memory: then the file is in it afterwards.
    @Test func readingLeavesNothingOfAPhotoInTheMacsMemory() throws {
        try withFile(PhotoFile.webP.content()) { file in
            func expectNothing(sourceLocation: SourceLocation = #_sourceLocation, after read: () throws -> Void) throws {
                try MacMemory.forget(fileAtPath: file.path)
                try #require(try MacMemory.pages(ofFileAtPath: file.path) == 0)
                try read()
                #expect(try MacMemory.pages(ofFileAtPath: file.path) == 0, sourceLocation: sourceLocation)
            }
            let decoder = ChidoriImageDecoder()
            try expectNothing { _ = try decoder.photoMetadata(atPath: file.path) }
            try expectNothing {
                _ = try decoder.thumbnailJPEG(
                    atPath: file.path, kind: .photo, spec: .current, cancellation: ReadCancellation())
            }
            try expectNothing { _ = try ImageIOLargePhotoLoader().readFile(atPath: file.path, isCanceled: { false }) }
            // An ordinary read shows that this can tell.
            _ = try Data(contentsOf: file)
            #expect(try MacMemory.pages(ofFileAtPath: file.path) > 0)
        }
    }

    // MARK: - Helpers

    private func properties(_ source: CGImageSource?) -> [CFString: Any] {
        source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
    }

    private func width(_ source: CGImageSource?) -> Int? { properties(source)[kCGImagePropertyPixelWidth] as? Int }

    private func orientation(_ source: CGImageSource?) -> Int? {
        properties(source)[kCGImagePropertyOrientation] as? Int
    }

    /// - Parameter error: Why there is no thumbnail, if that is known.
    private func expectUnreadable<Failure: Error & Equatable>(
        _ path: String, asThumbnail error: Failure = ImageDecodingError.unreadable,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let decoder = ChidoriImageDecoder()
        #expect(throws: ImageDecodingError.unreadable, sourceLocation: sourceLocation) {
            try decoder.photoMetadata(atPath: path)
        }
        #expect(throws: error, sourceLocation: sourceLocation) {
            try decoder.thumbnailJPEG(atPath: path, kind: .photo, spec: .current, cancellation: ReadCancellation())
        }
    }

    private func withFile<Result>(_ content: Data, _ body: (URL) throws -> Result) throws -> Result {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "chidori-partly-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "photo.jpg")
        try content.write(to: file)
        return try body(file)
    }
}
