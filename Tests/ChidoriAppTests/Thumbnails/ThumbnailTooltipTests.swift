// Scenarios: features/thumbnails/thumbnail-tooltips.feature, features/thumbnails/thumbnail-cells.feature
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// As long as names made with a CUID are.
private let longName = "tz4a98xxat96iws9zmbrgj3a.jpg"

private let missing = "The file is missing. Put it back, then choose Check for Changes."
private let unsupported = "chidori can't show this kind of file."

@MainActor
@Test(arguments: CellPlace.allCases)
func theTooltipHasTheNameThatCannotBeRead(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let isGrid = place.layout == .grid
    for state in [try loadedThumbnail(.square), .loading, nil] {
        shown.show(try cellItem(), state)
        #expect(shown.cell.tooltip() == (isGrid ? "" : "beach.jpg"))
        shown.show(try cellItem(named: longName), state)
        #expect(shown.cell.tooltip() == (place == .largestInGrid ? "" : longName))
        shown.show(try cellItem(named: "clip.mov", kind: .video), state)
        #expect(shown.cell.tooltip() == (isGrid ? "" : "clip.mov"))
    }
    #expect(shown.cell.view.accessibilityHelp() == nil)
}

@MainActor
@Test(arguments: CellPlace.allCases)
func theTooltipSaysWhatIsWrong(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    for name in ["beach.jpg", longName] {
        for (item, state, reason) in [
            (try cellItem(named: name, isMissing: true), nil, missing),
            (try cellItem(named: name, isMissing: true), try loadedThumbnail(.square), missing),
            (try cellItem(named: name, kind: .video, isMissing: true), .unavailable, missing),
            (try cellItem(named: name, kind: .unsupported), .unavailable, unsupported),
            (try cellItem(named: name, kind: .unsupported, isMissing: true), nil, missing),
        ] as [(MediaItem, ThumbnailState?, String)] {
            shown.show(item, state)
            #expect(shown.cell.tooltip() == "\(name)\n\(reason)")
            #expect(shown.cell.view.accessibilityHelp() == reason)
        }
    }
    // The same cell for other photos.
    shown.cell.configureUnavailable(itemID: 3, layout: place.layout)
    #expect(shown.cell.tooltip() == "chidori couldn't read the details of this photo or video.")
    shown.cell.configurePlaceholder(itemID: 2, layout: place.layout)
    #expect(shown.cell.tooltip() == "")
    #expect(shown.cell.view.accessibilityHelp() == nil)
}

@MainActor
@Test(arguments: CellPlace.allCases)
func badgeAndLabelKeepTheirTooltips(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let photo = try loadedThumbnail(.square)
    let names = try LabelNames().naming(.blue, LabelName("To print"))
    shown.show(
        try cellItem(isMissing: true, label: .blue, hasKeywords: true), photo,
        labels: ColorLabelText(names: names))
    let keywordBadge: NSView = try #require(shown.cell.keywordBadge)
    #expect(shown.cell.tooltip(over: keywordBadge) == "Has keywords")
    #expect(try shown.cell.tooltipOverLabel() == "To print (blue label)")
    #expect(shown.cell.tooltip() == "beach.jpg\n\(missing)")
    let missingBadge: NSView = try #require(shown.cell.missingBadge)
    #expect(shown.cell.tooltip(over: missingBadge) == "beach.jpg\n\(missing)")
    // A label with the name of its color has none.
    shown.show(try cellItem(isMissing: true, label: .blue), photo)
    #expect(try shown.cell.tooltipOverLabel() == "beach.jpg\n\(missing)")
}

/// Only once the user has waited for long, as the symbol does.
@MainActor
@Test(arguments: CellPlace.allCases)
func theTooltipSaysThatAPhotoIsStillLoading(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let names = place.layout == .grid ? "" : "beach.jpg"
    for (item, text) in [
        (try cellItem(), "The photo is still loading."), (try cellItem(kind: .video), "The video is still loading."),
    ] {
        shown.show(item, .loading)
        #expect(shown.cell.tooltip() == names)
        shown.cell.showsLoadingSymbol = true
        #expect(shown.cell.tooltip() == "beach.jpg\n\(text)")
        shown.show(item, try loadedThumbnail(.square))
        #expect(shown.cell.tooltip() == names)
    }
    shown.cell.configurePlaceholder(itemID: 2, layout: place.layout)
    shown.cell.showsLoadingSymbol = true
    #expect(shown.cell.tooltip() == "The photo is still loading.")
    shown.showLoading(try cellItem(isMissing: true))
    #expect(shown.cell.tooltip() == "beach.jpg\n\(missing)", "that matters more")
}

// MARK: - What the model knows

/// What a thumbnail can fail with, and what the line below it and the tooltip say then.
private let failures: [(any Error & Sendable, String, String)] = [
    (ThumbnailServiceError.volumeUnavailable, "NAS away", "The NAS doesn't answer. chidori tries again by itself."),
    (NASReadError.timedOut, "Too slow", "The file took too long to load. Right-click it and choose Try Again."),
    (ImageDecodingError.timedOut, "Too slow", "The file took too long to load. Right-click it and choose Try Again."),
    (ImageDecodingError.unreadable, "Unreadable", "The file couldn't be read. Right-click it and choose Try Again."),
    (CatalogError.storageFailure, "Unreadable", "The file couldn't be read. Right-click it and choose Try Again."),
    (LargePhotoError.noMemory, "No memory",
     "There isn't enough memory to show the photo. Right-click it and choose Try Again."),
    (LargePhotoError.damaged, "Damaged", "The file is damaged."),
    (LargePhotoError.tooLarge, "Too large", "The photo is too large to show."),
    (ImageDecodingError.unsupported, "Unsupported", unsupported),
    (ImageDecodingError.toolUnavailable, "No FFmpeg",
     "FFmpeg, which chidori needs for videos, is missing. Install it with Homebrew, then choose Check for Changes."),
]

@MainActor
@Test(arguments: failures.indices, [ThumbnailGridViewLayout.grid, .filmstrip])
func theTooltipSaysWhyAThumbnailFailed(failure: Int, layout: ThumbnailGridViewLayout) async throws {
    let (error, state, reason) = failures[failure]
    let generator = FakeThumbnailGenerator()
    generator.setFailure(error)
    let folder = try await LargeFolder(names: ["a.jpg"], thumbnailGenerator: generator)
    defer { folder.remove() }
    let id = try #require(folder.item(named: "a.jpg")).id
    let grid = SmallGrid(model: folder.model, layout: layout)
    defer { grid.coordinator.tearDown() }
    // One that failed because of the NAS is tried again once, when its cell asks for it.
    await waitUntil {
        grid.update()
        return folder.model.recovery == nil && folder.model.thumbnails[id] == .unavailable
    }
    grid.update()
    let cell = try #require(grid.collectionView.item(at: IndexPath(item: 0, section: 0)) as? ThumbnailCollectionItem)
    let (calls, reads) = (generator.callCount, folder.probe.itemReadCount)
    #expect(cell.tooltip() == "a.jpg\n\(reason)")
    #expect(cell.view.accessibilityHelp() == reason)
    #expect(cell.line?.stringValue == state)
    #expect(cell.view.accessibilityLabel() == "a.jpg, Photo, \(state)")
    #expect(generator.callCount == calls && folder.probe.itemReadCount == reads, "nothing is read for it")

    generator.setFailure(nil)
    folder.model.clearUnavailableThumbnailStates()
    grid.update()
    await waitUntil { folder.thumbnail(of: id) != nil }
    grid.update()
    #expect(cell.tooltip() == (layout == .grid ? "" : "a.jpg"))
    #expect(cell.view.accessibilityHelp() == nil)
    #expect(cell.line?.stringValue == "")
}

/// Otherwise, chidori would remember one for every photo that ever failed.
@MainActor
@Test func theReasonIsForgottenWithTheProblem() async throws {
    let generator = FakeThumbnailGenerator()
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"], thumbnailGenerator: generator)
    defer { folder.remove() }
    let model = folder.model
    let (a, b) = (try #require(folder.item(named: "a.jpg")), try #require(folder.item(named: "b.jpg")))
    func fail() async {
        // Nothing tries again by itself after this one.
        generator.setFailure(ImageDecodingError.unsupported)
        for item in [a, b] { model.requestThumbnail(for: item) }
        await waitUntil { [a, b].allSatisfy { model.thumbnails[$0.id] == .unavailable } }
        generator.setFailure(nil)
    }
    model.releaseThumbnails()
    await fail()
    #expect(Set(model.thumbnails.failures.keys) == [a.id, b.id])

    // As when a check finds another file there.
    model.thumbnails.remove(a.id)
    #expect(Set(model.thumbnails.failures.keys) == [b.id])
    model.clearUnavailableThumbnailStates()
    #expect(model.thumbnails.failures.isEmpty)

    await fail()
    #expect(model.thumbnails.failures.count == 2)
    model.releaseThumbnails()
    #expect(model.thumbnails.failures.isEmpty, "as when another folder opens")

    await fail()
    model.clearUnavailableThumbnailStates()
    model.requestThumbnail(for: a)
    await waitUntil { folder.thumbnail(of: a.id) != nil }
    #expect(model.thumbnails.failures.isEmpty, "loaded")
}

/// The label is at the right end of the line. The rest of it says nothing about the label.
@MainActor
@Test(arguments: CellPlace.allCases)
func onlyTheLabelInTheLineHasItsTooltip(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(
        try cellItem(isMissing: true, label: .blue),
        labels: ColorLabelText(names: try LabelNames().naming(.blue, LabelName("To print"))))
    #expect(try shown.cell.tooltipOverLabel() == "To print (blue label)")
    let text = try #require(shown.cell.labelText)
    let width = text.attributedStringValue.size().width
    #expect(shown.cell.tooltip(at: NSPoint(x: text.frame.minX + 4, y: text.frame.midY)) == "beach.jpg\n\(missing)")
    // Where macOS asks for it, and what it gets there, at a point in the text and not in the cell.
    let area = try #require(text.trackingAreas.first?.rect)
    #expect(area.maxX == text.bounds.maxX && abs(area.width - width - 2) < 0.01, "\(area)")
    let owner = try #require(shown.cell.view as? any NSViewToolTipOwner)
    let edge = NSPoint(x: area.minX + 0.5, y: area.midY)
    #expect(owner.view(text, stringForToolTip: 0, point: edge, userData: nil) == "To print (blue label)")
    // The same cell for a photo without a label.
    shown.show(try cellItem())
    _ = shown.cell.tooltip()
    #expect(text.trackingAreas.isEmpty)
}

/// Each size has another cell. AppKit keeps the area of a tooltip when its view grows.
@MainActor
@Test func theTooltipIsForAllOfTheCell() throws {
    let cell = ThumbnailCollectionItem()
    for side in [100.0, 300, 150] {
        cell.view.setFrameSize(NSSize(width: side, height: side + 30))
        let areas = cell.view.trackingAreas.map(\.rect)
        #expect(areas == [cell.view.bounds], "\(cell.view.trackingAreas)")
    }
}
