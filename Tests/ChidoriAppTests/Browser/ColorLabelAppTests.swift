// Covers features/labeling/color-labels.feature.
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@Test func colorLabelTextNamesAndFolderDetails() throws {
    #expect(ColorLabelText.colors.name(for: .red) == "Red")
    #expect(ColorLabelText.colors.name(for: .yellow) == "Yellow")
    #expect(ColorLabelText.colors.name(for: .green) == "Green")
    #expect(ColorLabelText.colors.name(for: .blue) == "Blue")
    #expect(ColorLabelText.colors.name(for: .purple) == "Purple")
    #expect(ColorLabelText.colors.labelText(for: nil) == "No label")
    #expect(ColorLabelText.colors.labelText(for: .red) == "Red label")

    let folder = try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/Photos"),
        indexState: .indexed,
        colorLabel: .green,
        lastCheckedAt: 5
    )
    let nodes = FolderList(rows: [LibraryFolderRow(folder: folder, depth: 0)]).nodes
    #expect(nodes.first?.accessibilityLabel == "Photos, Indexed, Green label")

    var unlabeled = folder
    unlabeled.setColorLabel(nil)
    let unlabeledNodes = FolderList(rows: [LibraryFolderRow(folder: unlabeled, depth: 0)]).nodes
    #expect(unlabeledNodes.first?.accessibilityLabel == "Photos, Indexed")
}

/// The row of a folder in the tree.
@MainActor
private func folderRow(_ label: ChidoriDomain.Label?) throws -> OutlineRowCellView {
    let folder = try Folder(
        id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .indexed,
        colorLabel: label, lastCheckedAt: 5
    )
    let tree = OutlineTreeController<Int64>()
    tree.setNodes(FolderList(rows: [LibraryFolderRow(folder: folder, depth: 0)]).nodes)
    return try #require(tree.outlineView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? OutlineRowCellView)
}

@MainActor
@Test func aLabeledFolderHasADotInItsColorNextToTheName() throws {
    /// The tints of the pictures that are shown, without the mark's.
    func dots(_ row: OutlineRowCellView) -> [NSColor] {
        row.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }.compactMap(\.contentTintColor)
    }
    for label in ChidoriDomain.Label.allCases {
        let row = try folderRow(label)
        #expect(dots(row) == [label.nsColor], "\(label)")
        #expect(row.detailText == ColorLabelText.colors.name(for: label))
        #expect(row.accessibilityLabel() == "Library, Indexed, \(ColorLabelText.colors.labelText(for: label))")
    }
    let unlabeled = try folderRow(nil)
    #expect(dots(unlabeled).isEmpty)
    #expect(unlabeled.detailText == nil)
}

/// Rows are reused, and while a folder is read, the row says so instead.
@MainActor
@Test func aReusedOrLoadingRowShowsNoOldDot() throws {
    let row = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    let dot = try #require(row.subviews.compactMap { $0 as? NSImageView }.last)
    let title = try #require(row.subviews.compactMap { $0 as? NSTextField }.first)
    let name = String(repeating: "long name ", count: 10)
    let red = ColorLabelText.colors.outlineDetail(for: .red)
    func titleEnd() -> CGFloat {
        row.layoutSubtreeIfNeeded()
        return title.frame.maxX
    }
    row.configure(title: name, detail: nil)
    let unlabeledEnd = titleEnd()
    row.configure(title: name, detail: red)
    #expect(!dot.isHidden)
    #expect(titleEnd() < unlabeledEnd)

    row.configure(title: name, detail: nil)
    #expect(dot.isHidden)
    #expect(titleEnd() == unlabeledEnd)

    row.configure(title: name, detail: red)
    row.configure(title: name, detail: red, isLoading: true)
    #expect(dot.isHidden)
    #expect(row.detailText == "Loading…")
}

/// On the sidebar and on a selected row, whose colors come from macOS.
@MainActor
@Test func aFolderLabelIsEasyToRead() throws {
    let row = try folderRow(.red)
    let name = try #require(row.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("Red") })
    let color = try #require(name.textColor)
    for (appearance, whites) in [
        (NSAppearance.Name.aqua, [0.95, 0.90]), (.darkAqua, [0.15, 0.19]),
        (.accessibilityHighContrastAqua, [0.95, 0.90]), (.accessibilityHighContrastDarkAqua, [0.15, 0.19]),
    ] {
        for white in whites {
            #expect(try contrast(of: color, onWhite: white, in: appearance) >= 4.5, "\(appearance.rawValue), \(white)")
        }
    }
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
        metadata: .photo(metadata),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        colorLabel: .blue
    )
    let cell = ThumbnailCollectionItem()
    cell.loadView()
    cell.configure(item: item, state: try loadedThumbnail(.square))
    #expect(cell.view.accessibilityLabel() == "a.jpg, Photo, Blue label")
    let texts = cell.view.subviews
        .compactMap { $0 as? NSTextField }
        .map(\.stringValue)
    #expect(texts.contains("● Blue label"))

    let missing = try MediaItem(
        id: 2,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/missing.jpg"),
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

    await model.setFolderLabel(.red, for: [rootID])
    #expect(model.folderLabelError == nil)
    #expect(model.folderRows.first?.folder.colorLabel == .red)
    #expect(model.folderContents?.folder?.colorLabel == .red)
    #expect(try environment.catalogStore.folder(id: rootID)?.colorLabel == .red)
    #expect(model.folderNodes.first?.accessibilityLabel.hasSuffix(", Red label") == true)

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(model.selectedItemID == itemID)
    #expect(model.folderContents?.items.first?.colorLabel == .blue)
    #expect(try environment.catalogStore.mediaItems(ids: [itemID]).first?.colorLabel == .blue)

    await model.setFolderLabel(nil, for: [rootID])
    await model.setSelectedItemLabel(nil)
    #expect(model.labelError == nil)
    #expect(model.folderRows.first?.folder.colorLabel == nil)
    #expect(model.folderContents?.folder?.colorLabel == nil)
    #expect(model.folderContents?.items.first?.colorLabel == nil)
    #expect(try environment.catalogStore.folder(id: rootID)?.colorLabel == nil)
    #expect(try environment.catalogStore.mediaItems(ids: [itemID]).first?.colorLabel == nil)
}

@MainActor
@Test func appModelReportsMissingLabelTargetsAndClearsErrorAfterSuccess() async throws {
    let (_, model, rootID, _, directory) = try await indexedLibraryWithPhoto()
    defer { try? FileManager.default.removeItem(at: directory) }

    await model.setFolderLabel(.red, for: [999_999])
    #expect(model.folderLabelError == .notFound)
    #expect(!(model.folderLabelError?.userMessage.isEmpty ?? true))

    await model.setFolderLabel(.green, for: [rootID])
    #expect(model.folderLabelError == nil)
    #expect(model.folderRows.first?.folder.colorLabel == .green)

    model.selectItem(999_999)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(!(model.labelError?.userMessage.isEmpty ?? true))
    #expect(model.selectedItemID == nil)
    let sequenceAfterFirstFailure = model.labelErrorSequence

    // Repeating the same failure advances the announcement token.
    model.selectItem(999_999)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemMoved)
    #expect(model.labelErrorSequence == sequenceAfterFirstFailure + 1)

    // Choosing a folder clears a stale label error.
    await model.setFolderLabel(.red, for: [999_999])
    await model.selectFolder(rootID)
    #expect(model.labelError == nil && model.folderLabelError == nil)
    await model.setFolderLabel(.red, for: [999_999])
    await model.refreshLibrary()
    #expect(model.folderLabelError == nil)
}
