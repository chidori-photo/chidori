import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for the disconnect message scenarios in
// features/indexing/nas-outages.feature.

/// Reads photos, but finds no ffprobe for videos.
private struct NoVideoToolDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.toolUnavailable
    }
}

/// A library whose only index job was just interrupted by a disconnect.
@MainActor
private struct InterruptedLibrary {
    static let rootPath = "/Volumes/Test/Library"

    let model: AppModel
    let fileSystem: FakeFileSystem
    let mountResolver = MutableMountResolver("/Volumes/Test")

    /// The share fails one listing but is mounted again by the time the app
    /// looks, as after a brief network drop.
    init(directory: URL) async throws {
        fileSystem = FakeFileSystem([
            Self.rootPath: [
                FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
            ],
        ])
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            decoder: NoVideoToolDecoder(),
            mountResolver: mountResolver
        )
        try addLibraryRoot(to: environment)
        // The root is listed before Photos, so the job registers Photos and
        // is then interrupted while listing it.
        fileSystem.setFailure(.unavailable, at: Self.rootPath + "/Photos")
        model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
        await model.start()
        await model.indexEverything()
    }

    var snapshot: LibrarySnapshot? {
        guard case .ready(let snapshot) = model.libraryState else {
            return nil
        }
        return snapshot
    }
}

@MainActor
@Test func disconnectMessageStaysWhenTheVolumeComesBack() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await InterruptedLibrary(directory: directory)
    let model = library.model
    #expect(library.snapshot?.volumeStatus?.availability == .available)
    #expect(library.snapshot?.coverage?.activeJob?.status == .interrupted)
    #expect(model.indexingError == .volumeDisconnected)

    await model.refreshLibrary()
    #expect(model.indexingError == .volumeDisconnected)

    let photos = try #require(
        model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }
    )
    await model.selectFolder(photos.folder.id)
    #expect(model.selectedFolderID == photos.folder.id)
    #expect(model.indexingError == .volumeDisconnected)

    library.mountResolver.setPath(nil)
    await model.refreshLibrary()
    #expect(library.snapshot?.volumeStatus?.availability == .unavailable)
    #expect(model.indexingError == .volumeDisconnected)
    library.mountResolver.setPath("/Volumes/Test")
    await model.refreshLibrary()
    #expect(library.snapshot?.volumeStatus?.availability == .available)
    #expect(model.indexingError == .volumeDisconnected)
}

@MainActor
@Test func dismissingTheDisconnectMessageKeepsTheJobResumable() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await InterruptedLibrary(directory: directory)
    let model = library.model
    #expect(model.indexingError == .volumeDisconnected)

    model.dismissIndexingError()
    #expect(model.indexingError == nil)
    await model.refreshLibrary()
    #expect(model.indexingError == nil)
    #expect(library.snapshot?.coverage?.activeJob?.status == .interrupted)
}

@MainActor
@Test func resumingRemovesTheDisconnectMessageUntilTheNextDisconnect() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await InterruptedLibrary(directory: directory)
    let model = library.model
    #expect(model.indexingError == .volumeDisconnected)

    let photosPath = InterruptedLibrary.rootPath + "/Photos"
    library.fileSystem.setFailure(nil, at: photosPath)
    await model.resumeIndexing()
    #expect(model.indexingError == nil)
    #expect(library.snapshot?.coverage?.isComplete == true)

    library.fileSystem.setFailure(.unavailable, at: photosPath)
    await model.indexEverything()
    #expect(library.snapshot?.coverage?.activeJob?.status == .interrupted)
    #expect(model.indexingError == .volumeDisconnected)
}

@MainActor
@Test func resumingThatFailsForAnotherReasonShowsThatReason() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await InterruptedLibrary(directory: directory)
    let model = library.model
    #expect(model.indexingError == .volumeDisconnected)

    let photosPath = InterruptedLibrary.rootPath + "/Photos"
    library.fileSystem.setListing(
        [FileEntry(name: "clip.mov", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)],
        at: photosPath
    )
    library.fileSystem.setFailure(nil, at: photosPath)
    await model.resumeIndexing()
    #expect(model.indexingError == .decoderUnavailable)
}

@MainActor
@Test func disconnectMessageStaysWhenResumingFindsNoVolume() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await InterruptedLibrary(directory: directory)
    let model = library.model

    library.mountResolver.setPath(nil)
    await model.resumeIndexing()
    library.mountResolver.setPath("/Volumes/Test")
    await model.refreshLibrary()
    #expect(library.snapshot?.coverage?.activeJob?.status == .interrupted)
    #expect(model.indexingError == .volumeDisconnected)
}
