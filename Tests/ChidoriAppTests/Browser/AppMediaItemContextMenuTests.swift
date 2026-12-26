// Scenarios: features/browsing/media-item-actions.feature and
// features/browsing/opening-folders.feature
import Foundation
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
@Test func contextMenuOffersActionsByItemKindAndMissingState() throws {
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
        folderID: 1,
        snapshot: snapshot,
        snapshotRevision: 1,
        loadedItems: LoadedMediaItems(items),
        selection: MediaSelection(),
        accessibilityLabel: "Items"
    )

    let photoMenu = try #require(
        coordinator.makeContextMenu(for: IndexPath(item: 0, section: 0))
    )
    #expect(photoMenu.items.map(\.title) == [
        "Reveal in Finder", "Open in External Player",
    ])
    #expect(photoMenu.items.map(\.isEnabled) == [true, false])
    #expect(model.selectedItemID == items[0].id)

    let videoMenu = try #require(
        coordinator.makeContextMenu(for: IndexPath(item: 1, section: 0))
    )
    #expect(videoMenu.items.map(\.isEnabled) == [true, true])

    let unsupportedMenu = try #require(
        coordinator.makeContextMenu(for: IndexPath(item: 2, section: 0))
    )
    #expect(unsupportedMenu.items.map(\.isEnabled) == [true, false])

    let missingMenu = try #require(
        coordinator.makeContextMenu(for: IndexPath(item: 3, section: 0))
    )
    #expect(missingMenu.items.map(\.isEnabled) == [false, false])

    #expect(coordinator.makeContextMenu(for: nil) == nil)
    #expect(coordinator.makeContextMenu(for: IndexPath(item: 9, section: 0)) == nil)
}

/// The photos in view are about to go, so the menu doesn't offer what would be ignored.
@MainActor
@Test func contextMenuOffersNothingWhileAnotherFolderOpens() throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: false)
    let video = try contextMenuItem(id: 2, name: "b.mkv", kind: .video)
    let contents = OpenFolderContents(
        folder: try Folder(
            id: 1, volumeID: 1, parentID: nil, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 5),
        snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: [video.id]),
        loadedItems: LoadedMediaItems([video]))
    coordinator.update(
        folderID: 1, snapshot: contents.snapshot, snapshotRevision: 1, loadedItems: contents.loadedItems,
        selection: MediaSelection(), accessibilityLabel: "Items")
    model.folderContents = contents
    for (selected, isEnabled) in [(Int64(1), true), (2, false)] {
        model.selectedFolderID = selected
        let menu = try #require(coordinator.makeContextMenu(for: IndexPath(item: 0, section: 0)))
        #expect(menu.items.map(\.isEnabled) == [isEnabled, isEnabled])
    }
}
