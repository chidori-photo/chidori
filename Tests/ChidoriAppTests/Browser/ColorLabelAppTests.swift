// Covers features/labeling/color-labels.feature.
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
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
    let row = try #require(tree.outlineView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? OutlineRowCellView)
    row.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
    return row
}

/// The texts that a row shows, from the name to the number.
@MainActor
private func texts(in row: OutlineRowCellView) -> [String] {
    row.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }.map(\.stringValue)
}

@MainActor
@Test func aLabeledFolderHasADotAndSaysTheNameInItsTooltip() throws {
    for label in ChidoriDomain.Label.allCases {
        let row = try folderRow(label)
        #expect(try RenderedRow(row).dot != nil, "\(label)")
        #expect(texts(in: row) == ["Library"], "without the word")
        #expect(row.toolTip == "Library\nIndexed\n\(ColorLabelText.colors.labelText(for: label))")
        #expect(row.accessibilityLabel() == "Library, Indexed, \(ColorLabelText.colors.labelText(for: label))")
    }
    let unlabeled = try folderRow(nil)
    #expect(try RenderedRow(unlabeled).dot == nil)
    #expect(unlabeled.toolTip == "Library\nIndexed")
}

/// The dot alone says which label it is, so it keeps its color in a highlighted row, where macOS draws
/// symbols in white. Blue would be hard to see there without a ring.
@MainActor
@Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [NSView.BackgroundStyle.normal, .emphasized])
func theDotsOfTheFiveLabelsStayApart(appearance: NSAppearance.Name, background: NSView.BackgroundStyle) throws {
    /// How far two colors are apart, where black and white are at 441.
    func distance(_ one: CellPicture.Pixel, _ other: CellPicture.Pixel) -> Double {
        let parts = [(one.red, other.red), (one.green, other.green), (one.blue, other.blue)]
        return parts.reduce(0) { $0 + pow(Double($1.0) - Double($1.1), 2) }.squareRoot()
    }
    let white = CellPicture.Pixel(red: 255, green: 255, blue: 255)
    var colors: [CellPicture.Pixel] = []
    var places: Set<[CGFloat]> = []
    for label in ChidoriDomain.Label.allCases {
        let row = try folderRow(label)
        row.backgroundStyle = background
        let picture = try RenderedRow(row, in: appearance)
        let dot = try #require(picture.dot, "\(label)")
        #expect(dot.size == NSSize(width: OutlinePresentationMetrics.dotSize, height: OutlinePresentationMetrics.dotSize))
        places.insert([dot.minX, dot.minY])
        colors.append(try #require(picture.color(at: NSPoint(x: dot.midX, y: dot.midY))))
        for beside in [dot.minX - 0.75, dot.maxX + 0.75] {
            let color = picture.color(at: NSPoint(x: beside, y: dot.midY))
            #expect(color == (background == .emphasized ? white : nil), "\(label)")
        }
    }
    #expect(places.count == 1)
    for (index, color) in colors.enumerated() {
        for other in colors[(index + 1)...] + [white] {
            #expect(distance(color, other) > 100, "\(color) and \(other)")
        }
    }
}

/// Rows are reused, and the dot stays while the folder's subfolders are looked for.
@MainActor
@Test func aReusedRowShowsNoOldDot() throws {
    let row = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
    let title = try #require(row.subviews.compactMap { $0 as? NSTextField }.first)
    let name = String(repeating: "long name ", count: 10)
    let red = ColorLabelText.colors.outlineDetail(for: .red)
    struct Shown: Equatable {
        let titleEnd: CGFloat
        let dot: NSRect?
    }
    func shown(_ detail: OutlineDetail?, isLoading: Bool = false) throws -> Shown {
        row.configure(title: name, detail: detail, isLoading: isLoading)
        let picture = try RenderedRow(row)
        return Shown(titleEnd: title.frame.maxX, dot: picture.dot)
    }
    let unlabeled = try shown(nil)
    #expect(unlabeled.dot == nil)
    let labeled = try shown(red)
    #expect(labeled.titleEnd == unlabeled.titleEnd - OutlinePresentationMetrics.dotSize)
    #expect(try shown(nil) == unlabeled)

    let loading = try shown(red, isLoading: true)
    #expect(texts(in: row) == [name, "Loading…"])
    let loadingDot: NSRect = try #require(loading.dot)
    #expect(loadingDot == labeled.dot)
    #expect(try shown(red) == labeled)

    // Nor the ring that a dot has in a highlighted row.
    row.backgroundStyle = .emphasized
    row.configure(title: "Trips", detail: red)
    row.configure(title: "Trips", detail: nil)
    #expect(try RenderedRow(row).color(at: NSPoint(x: row.bounds.maxX - 4, y: row.bounds.midY)) == nil)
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
