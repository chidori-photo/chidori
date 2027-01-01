import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Works out where the photo shown is in the order, and which ones the arrow keys go to from there. It
/// remembers that until the selection or the order changes.
///
/// Loupe view and the toolbar below it are built again for each new thumbnail, and both ask the same one,
/// which `FolderContentsView` has, so neither goes through millions of IDs for what the other has found.
///
/// A class, so that it can note something while SwiftUI builds the view.
@MainActor
final class LoupeNeighborSearch {
    /// How often it went through the order to find the photo shown, for the tests.
    private(set) var count = 0
    private var found: (selectionRevision: Int, order: [Int64], place: Place?)?

    /// Positions in the order.
    private struct Place {
        let index: Int
        let next: Int?
        let previous: Int?
    }

    /// - Parameter contents: The open folder, as the view shows it.
    func neighbors(in contents: OpenFolderContents, of model: AppModel) -> (next: Int64?, previous: Int64?) {
        let order = contents.snapshot
        let place = place(in: contents, of: model)
        return (place?.next.map { order[$0] }, place?.previous.map { order[$0] })
    }

    /// Where the photo shown is, from 1. Nil if there is none, or if the view doesn't have it (anymore).
    func position(in contents: OpenFolderContents, of model: AppModel) -> Int? {
        place(in: contents, of: model).map { $0.index + 1 }
    }

    /// Lets go of the order, which can have millions of IDs.
    func forget() {
        found = nil
    }

    private func place(in contents: OpenFolderContents, of model: AppModel) -> Place? {
        // SwiftUI builds a view again when something changes that was read for it. It watches
        // `selection` but not `selectionRevision`, so this reads both every time.
        let selection = model.selection
        let selectionRevision = model.selectionRevision
        // Not `folderSnapshotRevision`: inside a view of AppKit's, SwiftUI can build this one again for
        // the new revision before it gets the new `contents`. What was found in the old order would
        // stay then. Comparing takes no time while both are the same array in memory.
        let order = contents.snapshot.itemIDs
        if let found, found.selectionRevision == selectionRevision, found.order == order {
            // A refresh often brings the same order as a new array. Keeping that one makes the next
            // comparison quick again, and lets go of the old one.
            self.found?.order = order
            return found.place
        }
        let place = selection.activeID.flatMap { index(of: $0, in: order) }.map { index in
            let (next, previous) = selection.neighborIndices(
                of: index, in: order, withinSelection: selection.count > 1)
            return Place(index: index, next: next, previous: previous)
        }
        found = (selectionRevision, order, place)
        return place
    }

    /// Looks first where an arrow key goes from the last photo, and where that one was. An ID is in the
    /// order only once, so if it is there, that is its place.
    private func index(of itemID: Int64, in order: [Int64]) -> Int? {
        let last = found?.place
        for case let index? in [last?.next, last?.previous, last?.index]
        where order.indices.contains(index) && order[index] == itemID {
            return index
        }
        count += 1
        return order.firstIndex(of: itemID)
    }
}

/// The active photo, large. The thumbnail is there at once, in the size and place of
/// the photo, until that is loaded.
///
/// It fills the space it gets and knows nothing about the window, so a panel can take
/// some of that space on the right.
struct LoupeView: View {
    let model: AppModel
    let contents: OpenFolderContents
    /// `@State` keeps the same one while SwiftUI makes this view again and again.
    @State var neighborSearch = LoupeNeighborSearch()

    @Environment(\.displayScale) private var displayScale
    @ScaledMetric private var messageHeight: CGFloat = 36
    @State private var loaded: LoadedPhoto?
    @State private var problem: Problem?
    /// The size the photo is loaded for. While the user resizes this view, it stays,
    /// because another size means reading the file again.
    @State private var box: PixelSize?
    @State private var isResizingWindow = false
    /// Dragging the filmstrip's edge gives the photo other sizes just as quickly.
    private var isResizing: Bool { isResizingWindow || model.filmstripSize.isDragging }
    @State private var attempt = 0
    /// Names this view among those that ask for thumbnails.
    @State private var ownerID = UUID()

    /// `SeenPhotos.large` knows which item it is of.
    private struct LoadedPhoto {
        let photo: LargePhoto
        let image: CGImage?
    }

    private struct Problem: Equatable {
        let item: MediaItem
        let error: LargePhotoError
    }

    /// An item whose file is to be loaded. Two are equal if the file is the same. A color
    /// label doesn't matter, because the file doesn't have to be loaded again for one.
    private struct ItemFile: Equatable {
        let item: MediaItem

        static func == (one: ItemFile, other: ItemFile) -> Bool {
            one.item.id == other.item.id && one.item.isSameFile(as: other.item)
        }
    }

    /// Everything that loading the photo shown depends on. Its neighbors aren't part of
    /// it: another request ends the load before, and the photo would be read again.
    private struct Request: Equatable {
        let shown: ItemFile?
        let box: PixelSize?
        /// The same for all levels but the whole photo, so that none reads the file again.
        let needsEveryPixel: Bool
        let attempt: Int
    }

    /// What to load ahead, and for which photo.
    private struct Neighbors: Equatable {
        let shown: ItemFile?
        let next: ItemFile?
        let previous: ItemFile?
        let box: PixelSize?
    }

    var body: some View {
        let item = model.selectedItem
        let message = message(for: item)
        // Where the arrow keys go.
        let neighborIDs = neighborSearch.neighbors(in: contents, of: model)
        let neighbors = neighbors(of: item, neighborIDs)
        let request = Request(
            shown: item.map(ItemFile.init), box: box,
            needsEveryPixel: needsEveryPixel(item), attempt: attempt
        )
        GeometryReader { space in
            VStack(spacing: 0) {
                photo(item, in: CGSize(
                    width: space.size.width,
                    height: max(0, space.size.height - (message == nil ? 0 : messageHeight))
                ))
                if let message {
                    messageLine(message)
                }
            }
            .onChange(of: pixels(in: space.size), initial: true) { _, pixels in
                if !isResizing {
                    box = pixels
                }
            }
            .onChange(of: isResizing) {
                if !isResizing {
                    box = pixels(in: space.size)
                }
            }
        }
        // Another request cancels the task before, and so does closing the view.
        .task(id: request) {
            await load(request, neighbors)
        }
        // A task of its own, so that new neighbors don't cancel the one above.
        .task(id: neighbors) {
            await loadAhead(neighbors)
        }
        .onChange(of: [neighborIDs.next, neighborIDs.previous].compactMap { $0 }, initial: true) { _, ids in
            model.loadItemsIfNeeded(ids: ids)
        }
        .onChange(of: model.loupe?.retryCount) {
            // The line below the photo stays until it is there, so nothing moves if it fails again.
            if item.flatMap(problem) != nil, model.outage.largePhotoLoad == nil {
                attempt += 1
            }
        }
        .onChange(of: thumbnailRequest(item), initial: true) { old, new in
            if old.itemID != new.itemID, let itemID = old.itemID {
                model.thumbnails.cancelRequest(for: itemID, owner: ownerID)
            }
            if new.isNeeded, let itemID = new.itemID {
                model.requestThumbnail(forItemID: itemID, priority: .visible, owner: ownerID)
            }
        }
        .onChange(of: message) {
            if let message {
                Announcement.post(message)
            }
        }
        .onAppear {
            // So that the thumbnail isn't released while it is shown.
            model.visibleItemIDsByView[ownerID] = { [weak model = model] in
                [model?.selectedItemID].compactMap { $0 }
            }
            // A Loupe view from before can still be there: SwiftUI may close it late. Its photo isn't on the
            // screen anymore, so it doesn't say what the user sees.
            if model.seenPhotos.large?.viewID != ownerID {
                model.seenPhotos.large = nil
            }
        }
        .onDisappear(perform: close)
    }

    private func close() {
        model.visibleItemIDsByView.removeValue(forKey: ownerID)
        if let itemID = model.selectedItemID {
            model.thumbnails.cancelRequest(for: itemID, owner: ownerID)
        }
        if model.seenPhotos.large?.viewID == ownerID {
            model.seenPhotos.large = nil
        }
        neighborSearch.forget()
        let photos = model.environment?.largePhotos
        Task { await photos?.freeMemory() }
    }

    // MARK: - What is shown

    private func photo(_ item: MediaItem?, in area: CGSize) -> some View {
        let picture = picture(of: item, in: area)
        // Also there without a photo, because it has the keyboard.
        return LoupePhotoArea(
            model: model, picture: picture, selection: model.selection, selectionRevision: model.selectionRevision
        ) { isResizingWindow = $0 }
            .onChange(of: LoupeZoom.Room(area: area, scale: displayScale), initial: true) { _, room in
                model.loupeZoom.room = room
            }
            .overlay {
                Group {
                    if model.selectedItemID == nil {
                        Text(Self.nothingSelected)
                            .font(.role(.explanation))
                    } else if picture.image == nil, let symbol = symbol(for: item).image {
                        Image(nsImage: symbol)
                            .foregroundStyle(.secondary)
                    }
                }
                // The large photo says it to VoiceOver.
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
    }

    private static let nothingSelected = "No photo selected"

    /// What stands in for the photo while there is no picture of it. It has failed only once
    /// neither the photo nor its thumbnail can still come.
    private func symbol(for item: MediaItem?) -> PlaceholderSymbol {
        guard let item else {
            let hasFailed = model.selectedItemID.map(model.unavailableItemIDs.contains) ?? false
            return hasFailed ? .failed : .photo
        }
        let hasFailed = problem(with: item) != nil && model.thumbnails[item.id] == .unavailable
        return .standIn(for: item, hasFailed: hasFailed)
    }

    private func picture(of item: MediaItem?, in area: CGSize) -> LoupePicture {
        guard let item else {
            return LoupePicture(
                itemID: model.selectedItemID, image: nil, size: .zero, level: .fit, chosenLevel: .fit,
                description: model.selectedItemID == nil ? Self.nothingSelected : "Loading photo"
            )
        }
        let loaded = loadedPhoto(of: item)
        var thumbnail: CGImage?
        if loaded == nil, case .loaded(let decoded)? = model.thumbnails[item.id] {
            thumbnail = decoded.cgImage
        }
        // Worked out from the room right here. The one that `loupeZoom` has is from before.
        let chosen = model.loupe?.level ?? .fit
        // After a check found the file that is shown already, that is known only from the photo.
        let full = loaded?.photo.fullSize ?? model.loupeZoom.size(of: item)
        let levels = full.map {
            ZoomLevels(full: $0, area: area, scale: displayScale, enlarges: model.loupeZoom.enlargesSmallPhotos)
        } ?? ZoomLevels()
        let level = model.canZoomLoupe ? levels.shown(for: chosen) : .fit
        let size: CGSize
        if let full {
            size = LoupeLayout.size(
                full: full, loaded: loaded?.photo.size, area: area, scale: displayScale,
                level: level, enlarges: model.loupeZoom.enlargesSmallPhotos
            )
        } else {
            size = thumbnail.map {
                LoupeLayout.size(ofThumbnail: CGSize(width: $0.width, height: $0.height), area: area)
            } ?? .zero
        }
        return LoupePicture(
            itemID: item.id,
            image: loaded?.image ?? thumbnail,
            size: size,
            level: level,
            chosenLevel: chosen,
            hasEveryPixel: loaded?.photo.isFullSize == true,
            clickShrinks: levels.isSmallerThanWhole(levels.other(than: level, last: model.loupeZoom.lastLevel)),
            canZoom: model.canZoomLoupe,
            description: LoupeText.description(of: item, labels: model.labelText)
        )
    }

    /// The photo in memory, unless it belongs to another file.
    private func loadedPhoto(of item: MediaItem) -> LoadedPhoto? {
        // `loaded` comes first: SwiftUI only builds the view again for a `@State` that was read before, and it
        // doesn't watch `seenPhotos`.
        guard let loaded, model.seenPhotos.large?.viewID == ownerID,
              model.seenPhotos.showsLargePhoto(of: item) else {
            return nil
        }
        return loaded
    }

    /// Below the photo and not over it.
    private func messageLine(_ message: String) -> some View {
        HStack(spacing: 12) {
            Text(message)
                // In the smallest window with both sides, the longer ones need two.
                .lineLimit(2)
            if let problem, LoupeText.canTryAgain(after: problem.error) {
                Button("Try Again") {
                    self.problem = nil
                    attempt += 1
                }
                .controlSize(.small)
            }
        }
        .font(.role(.explanation))
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: messageHeight)
    }

    private func message(for item: MediaItem?) -> String? {
        item.flatMap(problem).flatMap { LoupeText.messageBelowPhoto(for: $0.error) }
    }

    /// Why this photo can't be shown large, unless that was another file.
    private func problem(with item: MediaItem) -> Problem? {
        problem.flatMap { $0.item.id == item.id && $0.item.isSameFile(as: item) ? $0 : nil }
    }

    // MARK: - Loading

    private func pixels(in size: CGSize) -> PixelSize? {
        PixelSize(width: Int(size.width * displayScale), height: Int(size.height * displayScale))
    }

    /// Whether the photo is zoomed, in the room that `box` stands for. While the window is
    /// resized, that stays as it was, so nothing is loaded then.
    private func needsEveryPixel(_ item: MediaItem?) -> Bool {
        guard let chosen = model.loupe?.level, chosen != .fit else {
            return false
        }
        guard let box, let full = item.flatMap(model.loupeZoom.size) else {
            return true
        }
        let area = CGSize(width: CGFloat(box.width) / displayScale, height: CGFloat(box.height) / displayScale)
        let levels = ZoomLevels(full: full, area: area, scale: displayScale, enlarges: model.loupeZoom.enlargesSmallPhotos)
        return levels.shown(for: chosen) != .fit
    }

    private func neighbors(of item: MediaItem?, _ ids: (next: Int64?, previous: Int64?)) -> Neighbors {
        func file(_ id: Int64?) -> ItemFile? {
            id.flatMap { contents.loadedItems[$0] }.map(ItemFile.init)
        }
        return Neighbors(
            shown: item.map(ItemFile.init), next: file(ids.next), previous: file(ids.previous), box: box
        )
    }

    private struct ThumbnailRequest: Equatable {
        let itemID: Int64?
        let isNeeded: Bool
    }

    /// None while the window is closed, when it would be refused. SwiftUI keeps the view, which asks
    /// again only for another one.
    private func thumbnailRequest(_ item: MediaItem?) -> ThumbnailRequest {
        ThumbnailRequest(
            itemID: item?.id, isNeeded: !model.isWindowClosed && item.map { model.thumbnails[$0.id] == nil } ?? false
        )
    }

    private func loadAhead(_ neighbors: Neighbors) async {
        guard let item = neighbors.shown?.item, let box = neighbors.box else {
            return
        }
        await model.environment?.largePhotos.loadAhead(
            next: neighbors.next?.item, previous: neighbors.previous?.item, of: item, fitting: box
        )
    }

    private func load(_ request: Request, _ neighbors: Neighbors) async {
        guard let item = request.shown?.item, let box = request.box,
              let photos = model.environment?.largePhotos else {
            return
        }
        let endedOutages = model.outage.endedCount
        let id = UUID()
        model.outage.largePhotoLoad = id
        defer {
            // Another request may have taken its place.
            if model.outage.largePhotoLoad == id {
                model.outage.largePhotoLoad = nil
            }
        }
        do {
            // Also when zoomed, because this one is there sooner. It loads the neighbors
            // ahead too.
            let fitting = try await photos.show(
                item, fitting: box, next: neighbors.next?.item, previous: neighbors.previous?.item
            )
            if !request.needsEveryPixel || loadedPhoto(of: item)?.photo.isFullSize != true {
                show(fitting, of: item)
            }
            if request.needsEveryPixel, !fitting.isFullSize {
                show(try await photos.fullSize(of: item), of: item)
            }
            // Only now, because the whole photo can be in memory while its pixels fail each time.
            if !Task.isCancelled {
                model.outage.triedAgain.remove(.largePhoto(item.id))
            }
        } catch is CancellationError {
            // Another photo is shown by now.
        } catch {
            guard !Task.isCancelled else {
                return
            }
            // Anything else is an error of the catalog.
            let reason = error as? LargePhotoError ?? .unreadable
            problem = Problem(item: item, error: reason)
            // If only the photo with all its pixels failed, the user can still go back to the whole photo.
            if loadedPhoto(of: item) == nil {
                model.loupe?.failedItem = item
            }
            model.noteFailedLargePhoto(item.id, reason, endedOutages: endedOutages)
            if reason == .missing, !item.isMissing {
                // The NAS answers, so the catalog should know that the file is gone.
                model.checkFolderOfPhoto(item.folderID)
            }
        }
    }

    private func show(_ photo: LargePhoto, of item: MediaItem) {
        guard !Task.isCancelled else {
            return
        }
        model.noteLargePicture(.init(item: item, source: photo.source, viewID: ownerID))
        loaded = LoadedPhoto(photo: photo, image: photo.makeCGImage())
        model.loupeZoom.photoWasLoaded(item, size: photo.fullSize)
        problem = nil
        // Every change of `loupe` updates all views that read it.
        if model.loupe?.failedItem != nil {
            model.loupe?.failedItem = nil
        }
    }
}

#if DEBUG
/// Loupe view with one of the made-up photos, by its name.
@MainActor
private func loupePreview(_ name: String, level: ZoomLevel = .fit) -> some View {
    let model = PreviewFixtures.makeModel()
    let ids = model.folderContents?.snapshot.itemIDs ?? []
    model.selectItem(ids.first { model.folderContents?.loadedItems[$0]?.displayName == name })
    model.loupe = LoupeState(level: level)
    return FolderContentsView(model: model, snapshot: PreviewFixtures.snapshot())
        .frame(width: 1_000, height: 720)
}

#Preview("Photo") { loupePreview("beach.jpg") }

#Preview("50%") { loupePreview("beach.jpg", level: .half) }

#Preview("400%") { loupePreview("beach.jpg", level: .quadruple) }

#Preview("Video") { loupePreview("clip.mkv") }

#Preview("Missing") { loupePreview("missing.jpg") }

#Preview("Nothing selected") { loupePreview("") }
#endif
