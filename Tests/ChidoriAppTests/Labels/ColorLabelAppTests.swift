import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@Test func colorLabelTextNamesAndFolderDetails() throws {
    #expect(ColorLabelText.name(for: .red) == "Red")
    #expect(ColorLabelText.name(for: .yellow) == "Yellow")
    #expect(ColorLabelText.name(for: .green) == "Green")
    #expect(ColorLabelText.name(for: .blue) == "Blue")
    #expect(ColorLabelText.name(for: .purple) == "Purple")
    #expect(ColorLabelText.labelText(for: nil) == "No label")
    #expect(ColorLabelText.labelText(for: .red) == "Red label")
    #expect(ColorLabelText.folderDetail(indexState: .indexed, label: nil) == "Indexed")
    #expect(ColorLabelText.folderDetail(indexState: .indexed, label: .red) == "Indexed · Red label")

    let folder = Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/Photos"),
        indexState: .indexed,
        colorLabel: .green
    )
    let nodes = LibraryFolderOutline.nodes(from: [LibraryFolderRow(folder: folder, depth: 0)])
    #expect(nodes.first?.detail == "Indexed · Green label")
    #expect(nodes.first?.accessibilityLabel == "Photos, Indexed · Green label")
}

@MainActor
@Test func labeledMediaCellShowsTheLabelByTextAndInAccessibility() throws {
    let metadata = try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    let item = try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/a.jpg"),
        randomKey: try #require(RandomKey(1)),
        metadata: .photo(metadata),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        colorLabel: .blue
    )
    let cell = ThumbnailCollectionItem()
    cell.loadView()
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])
    cell.configure(item: item, state: .loaded(jpeg))
    #expect(cell.view.accessibilityLabel() == "a.jpg, Photo, Blue label")
    let texts = cell.view.subviews
        .compactMap { $0 as? NSTextField }
        .map(\.stringValue)
    #expect(texts.contains("Blue label"))

    let missing = try MediaItem(
        id: 2,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/missing.jpg"),
        randomKey: try #require(RandomKey(2)),
        metadata: .photo(metadata),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        isMissing: true,
        colorLabel: .red
    )
    cell.configure(item: missing, state: nil)
    #expect(cell.view.accessibilityLabel() == "missing.jpg, Missing, Red label")

    cell.configure(item: missing.withColorLabel(nil), state: nil)
    #expect(cell.view.accessibilityLabel() == "missing.jpg, Missing")
}

@MainActor
private func indexedLibraryWithPhoto() async throws -> (
    environment: AppEnvironment,
    model: AppModel,
    rootID: Int64,
    itemID: Int64,
    directory: URL
) {
    let directory = try makeTemporaryDirectory()
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(1)
    let itemID = try #require(model.folderContents?.items.first?.id)
    model.selectItem(itemID)
    return (environment, model, 1, itemID, directory)
}

@MainActor
@Test func appModelSetsAndClearsFolderAndSelectedItemLabels() async throws {
    let (environment, model, rootID, itemID, directory) = try await indexedLibraryWithPhoto()
    defer { try? FileManager.default.removeItem(at: directory) }

    await model.setFolderLabel(.red, for: rootID)
    #expect(model.labelError == nil)
    #expect(model.folderRows.first?.folder.colorLabel == .red)
    #expect(model.folderContents?.folder.colorLabel == .red)
    #expect(try environment.catalogStore.folder(id: rootID)?.colorLabel == .red)
    let folderNodes = LibraryFolderOutline.nodes(from: model.folderRows)
    #expect(folderNodes.first?.detail == "Indexed · Red label")

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(model.selectedItemID == itemID)
    #expect(model.folderContents?.items.first?.colorLabel == .blue)
    #expect(try environment.catalogStore.mediaItems(ids: [itemID]).first?.colorLabel == .blue)

    await model.setFolderLabel(nil, for: rootID)
    await model.setSelectedItemLabel(nil)
    #expect(model.labelError == nil)
    #expect(model.folderRows.first?.folder.colorLabel == nil)
    #expect(model.folderContents?.folder.colorLabel == nil)
    #expect(model.folderContents?.items.first?.colorLabel == nil)
    #expect(try environment.catalogStore.folder(id: rootID)?.colorLabel == nil)
    #expect(try environment.catalogStore.mediaItems(ids: [itemID]).first?.colorLabel == nil)
}

@MainActor
@Test func appModelReportsMissingLabelTargetsAndClearsErrorAfterSuccess() async throws {
    let (_, model, rootID, _, directory) = try await indexedLibraryWithPhoto()
    defer { try? FileManager.default.removeItem(at: directory) }

    await model.setFolderLabel(.red, for: 999_999)
    #expect(model.labelError == .folderNotFound)
    #expect(!(model.labelError?.userMessage.isEmpty ?? true))

    await model.setFolderLabel(.green, for: rootID)
    #expect(model.labelError == nil)
    #expect(model.folderRows.first?.folder.colorLabel == .green)

    model.selectItem(999_999)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemNotFound)
    #expect(!(model.labelError?.userMessage.isEmpty ?? true))
    let sequenceAfterFirstFailure = model.labelErrorSequence

    // Repeating the same failure advances the announcement token.
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemNotFound)
    #expect(model.labelErrorSequence == sequenceAfterFirstFailure + 1)

    // Choosing a folder clears a stale label error.
    await model.selectFolder(rootID)
    #expect(model.labelError == nil)
}
