// Scenarios: features/browsing/media-item-actions.feature and
// features/browsing/opening-folders.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func contextMenuItem(
    id: Int64,
    name: String,
    kind: MediaKind,
    isMissing: Bool = false
) throws -> MediaItem {
    let metadata: TechnicalMetadata
    switch kind {
    case .photo:
        metadata = .photo(try PhotoMetadata(captureDate: 1))
    case .video:
        metadata = .video(try VideoMetadata(durationMilliseconds: 1_000))
    case .unsupported:
        metadata = .unsupported
    }
    return try MediaItem(
        id: id,
        volumeID: 1,
        folderID: 1,
        kind: kind,
        path: try RelativePath("Library/\(name)"),
        metadata: metadata,
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        isMissing: isMissing
    )
}

@MainActor
@Test func theContextMenuHasOnlyWhatCanApply() throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: false)
    let items = [
        try contextMenuItem(id: 1, name: "a.jpg", kind: .photo),
        try contextMenuItem(id: 2, name: "b.mkv", kind: .video),
        try contextMenuItem(id: 3, name: "c.xyz", kind: .unsupported),
        try contextMenuItem(id: 4, name: "d.jpg", kind: .photo, isMissing: true),
    ]
    let snapshot = try MediaIDSnapshot(folderID: 1, itemIDs: items.map(\.id))
    coordinator.update(
        source: .folder(1),
        snapshot: snapshot,
        snapshotRevision: 1,
        loadedItems: LoadedMediaItems(items),
        selection: MediaSelection(),
        accessibilityLabel: "Items"
    )

    model.folderContents = OpenFolderContents(
        folder: try Folder(
            id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .indexed,
            lastCheckedAt: 1_000),
        snapshot: snapshot, loadedItems: LoadedMediaItems(items))
    model.selectedSource = .folder(1)

    let expected = [
        ["Color Label", "Rating", "Select and Add Keywords…", "-", "Reveal in Finder"],
        ["Color Label", "Rating", "Select and Add Keywords…", "-", "Reveal in Finder", "Open in External Player"],
        ["Color Label", "-", "Reveal in Finder"],
        ["Color Label", "Rating", "Select and Add Keywords…"],
    ]
    for (index, titles) in expected.enumerated() {
        let menu = try #require(coordinator.makeContextMenu(for: IndexPath(item: index, section: 0)))
        #expect(menuTitles(menu) == titles)
        #expect(grayItems(menu).isEmpty)
        #expect(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect(model.selection.isEmpty)
    }

    #expect(coordinator.makeContextMenu(for: nil) == nil)
    #expect(coordinator.makeContextMenu(for: IndexPath(item: 9, section: 0)) == nil)
}

/// The photos in view are about to go, so the menu says why nothing can be chosen.
@MainActor
@Test func theContextMenuIsGrayWhileAnotherFolderOpens() throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: false)
    let video = try contextMenuItem(id: 2, name: "b.mkv", kind: .video)
    let contents = OpenFolderContents(
        folder: try Folder(
            id: 1, volumeID: 1, parentID: nil, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 5),
        snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: [video.id]),
        loadedItems: LoadedMediaItems([video]))
    coordinator.update(
        source: .folder(1), snapshot: contents.snapshot, snapshotRevision: 1, loadedItems: contents.loadedItems,
        selection: MediaSelection(), accessibilityLabel: "Items")
    model.folderContents = contents
    let titles = ["Color Label", "Rating", "Select and Add Keywords…", "Reveal in Finder", "Open in External Player"]
    for (selected, gray) in [(Int64(2), titles), (1, [])] {
        model.selectedSource = .folder(selected)
        let menu = try #require(coordinator.makeContextMenu(for: IndexPath(item: 0, section: 0)))
        #expect(menuTitles(menu).filter { $0 != "-" } == titles)
        #expect(grayItems(menu) == Dictionary(uniqueKeysWithValues: gray.map { ($0, "A folder is still opening.") }))
    }
}
#endif
