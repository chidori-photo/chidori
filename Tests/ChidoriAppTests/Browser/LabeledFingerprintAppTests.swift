// Covers fingerprints of labeled photos in
// features/labeling/labels-and-moves.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriApp

/// Reads fingerprints only once the test opens the gate.
private final class GatedHasher: ContentHasher {
    let gate = AppTestGate()
    private let names = Mutex<[String]>([])
    private let fails: Bool

    init(fails: Bool = false) { self.fails = fails }

    var readNames: [String] { names.withLock { $0 } }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        names.withLock { $0.append(String(path.split(separator: "/").last ?? "")) }
        gate.blockUntilOpen()
        guard !fails else { throw ContentHashingError.unavailable }
        return try ContentFingerprint(fileSize: size, sha256: String(repeating: "a", count: 64))
    }
}

/// An open folder with four photos, none of which has a fingerprint.
@MainActor
private struct LabelingWindow {
    let hasher: GatedHasher
    let environment: AppEnvironment
    let model: AppModel
    let directory: URL
    let ids: [Int64]

    init(fails: Bool = false) async throws {
        hasher = GatedHasher(fails: fails)
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": (1...4).map {
                FileEntry(name: "\($0).jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
            }]),
            hasher: hasher
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        model = AppModel(openEnvironment: { environment })
        await model.start()
        await model.selectFolder(1)
        ids = try #require(model.folderContents?.snapshot.itemIDs)
        try #require(ids.count == 4)
    }

    func hashedIDs() throws -> [Int64] {
        try environment.catalogStore.mediaItems(ids: ids).filter { $0.contentFingerprint != nil }.map(\.id)
    }

    func close() {
        hasher.gate.open()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Test func labeledPhotosGetFingerprintsWithoutHoldingUpTheLabel() async throws {
    let window = try await LabelingWindow()
    defer { window.close() }
    let model = window.model
    model.selectItem(window.ids[0])
    await model.setSelectedItemLabel(.red)
    #expect(model.selectedItem?.colorLabel == .red)
    #expect(model.canLabelSelectedItem)
    await waitUntil { window.hasher.readNames == ["1.jpg"] }
    // The read still blocks, and other labels don't wait for it either.
    model.selectItem(window.ids[1])
    model.extendSelection(to: window.ids[2])
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try window.hashedIDs().isEmpty)

    window.hasher.gate.open()
    await waitUntil { (try? window.hashedIDs()) == Array(window.ids.prefix(3)) }
    #expect(window.hasher.readNames.sorted() == ["1.jpg", "2.jpg", "3.jpg"])
}

@MainActor
@Test func removingALabelReadsNothing() async throws {
    let window = try await LabelingWindow()
    defer { window.close() }
    window.hasher.gate.open()
    window.model.selectItem(window.ids[0])
    await window.model.setSelectedItemLabel(nil)
    window.model.selectItem(window.ids[1])
    await window.model.setSelectedItemLabel(.red)
    await waitUntil { (try? window.hashedIDs()) == [window.ids[1]] }
    await window.environment.indexer.waitForFingerprints()
    #expect(window.hasher.readNames == ["2.jpg"])
}

@MainActor
@Test func aLabelDuringAnOutageShowsNoError() async throws {
    let window = try await LabelingWindow(fails: true)
    defer { window.close() }
    let model = window.model
    window.hasher.gate.open()
    model.selectAllItems(activating: nil)
    await model.setSelectedItemLabel(.red)
    await waitUntil { !window.hasher.readNames.isEmpty }
    await window.environment.indexer.waitForFingerprints()
    #expect(window.hasher.readNames.count == 1)
    #expect(model.labelError == nil && model.rescanError == nil)
    #expect(try window.environment.catalogStore.mediaItems(ids: window.ids).allSatisfy { $0.colorLabel == .red })
}

/// The first read failed, so the photo has no fingerprint when it gets its label back.
@MainActor
@Test func aPhotoThatGetsItsLabelBackGetsAFingerprint() async throws {
    let window = try await LabelingWindow(fails: true)
    defer { window.close() }
    window.hasher.gate.open()
    window.model.selectItem(window.ids[0])
    await window.model.setSelectedItemLabel(.red)
    await waitUntil { window.hasher.readNames.count == 1 }
    await window.environment.indexer.waitForFingerprints()
    await window.model.setSelectedItemLabel(nil)
    await window.model.takeBack(.undo).value
    await waitUntil { window.hasher.readNames == ["1.jpg", "1.jpg"] }
}
