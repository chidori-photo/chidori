import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The active photo, large. The thumbnail is there at once, in the size and place of
/// the photo, until that is loaded.
///
/// It fills the space it gets and knows nothing about the window, so a panel can take
/// some of that space on the right.
struct LoupeView: View {
    let model: AppModel
    let contents: OpenFolderContents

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
    @State private var thumbnails = DecodedThumbnail()
    /// Names this view among those that ask for thumbnails.
    @State private var ownerID = UUID()

    private struct LoadedPhoto {
        let item: MediaItem
        let photo: LargePhoto
        let image: CGImage?
    }

    private struct Problem: Equatable {
        let item: MediaItem
        let error: LargePhotoError
    }

    /// Everything that a load depends on. A color label isn't part of it, because the
    /// same file doesn't have to be loaded again for one.
    private struct Request: Equatable {
        let item: MediaItem?
        let next: MediaItem?
        let previous: MediaItem?
        let box: PixelSize?
        let isZoomed: Bool
        let attempt: Int

        static func == (one: Request, other: Request) -> Bool {
            isSame(one.item, other.item) && isSame(one.next, other.next)
                && isSame(one.previous, other.previous) && one.box == other.box
                && one.isZoomed == other.isZoomed && one.attempt == other.attempt
        }

        private static func isSame(_ one: MediaItem?, _ other: MediaItem?) -> Bool {
            guard let one, let other else {
                return one == nil && other == nil
            }
            return one.id == other.id && one.isSameFile(as: other)
        }
    }

    var body: some View {
        let item = model.selectedItem
        let message = message(for: item)
        // Where the arrow keys go.
        let neighbors = model.selection.neighbors(
            in: contents.snapshot.itemIDs, withinSelection: model.selection.count > 1
        )
        let request = request(item, neighbors)
        GeometryReader { space in
            VStack(spacing: 0) {
                photo(item, in: LoupeLayout.photoArea(in: CGSize(
                    width: space.size.width,
                    height: space.size.height - (message == nil ? 0 : messageHeight)
                )))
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
            await load(request)
        }
        .onChange(of: [neighbors.next, neighbors.previous].compactMap { $0 }, initial: true) { _, ids in
            model.loadItemsIfNeeded(ids: ids)
        }
        .onChange(of: thumbnailRequest(item), initial: true) { old, new in
            if old.itemID != new.itemID, let itemID = old.itemID {
                model.cancelThumbnailRequest(for: itemID, owner: ownerID)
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
        }
        .onDisappear(perform: close)
    }

    private func close() {
        model.visibleItemIDsByView.removeValue(forKey: ownerID)
        if let itemID = model.selectedItemID {
            model.cancelThumbnailRequest(for: itemID, owner: ownerID)
        }
        let photos = model.environment?.largePhotos
        Task { await photos?.freeMemory() }
    }

    // MARK: - What is shown

    private func photo(_ item: MediaItem?, in area: CGSize) -> some View {
        let picture = picture(of: item, in: area)
        // Also there without a photo, because it has the keyboard.
        return LoupePhotoArea(model: model, picture: picture) { isResizingWindow = $0 }
            .overlay {
                Group {
                    if model.selectedItemID == nil {
                        Text(Self.nothingSelected)
                            .font(.callout)
                    } else if picture.image == nil, let symbol = PlaceholderSymbol.photo.image {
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

    private func picture(of item: MediaItem?, in area: CGSize) -> LoupePicture {
        guard let item else {
            return LoupePicture(
                itemID: model.selectedItemID, image: nil, size: .zero, isZoomed: false,
                description: model.selectedItemID == nil ? Self.nothingSelected : "Loading photo"
            )
        }
        let loaded = loadedPhoto(of: item)
        var thumbnail: CGImage?
        if loaded == nil, case .loaded(let data)? = model.thumbnailStates[item.id] {
            thumbnail = thumbnails.image(from: data)
        }
        let isZoomed = model.isLoupeZoomed
        let size: CGSize
        var isEnlarged = false
        if let full = loaded?.photo.fullSize ?? LoupeLayout.fullSize(of: item) {
            size = LoupeLayout.size(
                full: full, loaded: loaded?.photo.size, area: area, scale: displayScale,
                isZoomed: isZoomed, enlarges: model.enlargesSmallPhotos
            )
            // Half a pixel more is only rounding.
            isEnlarged = size.width * displayScale > CGFloat(full.width) + 0.5
        } else {
            size = thumbnail.map {
                LoupeLayout.size(ofThumbnail: CGSize(width: $0.width, height: $0.height), area: area)
            } ?? .zero
        }
        return LoupePicture(
            itemID: item.id,
            image: loaded?.image ?? thumbnail,
            size: size,
            isZoomed: isZoomed,
            isEnlarged: isEnlarged,
            canZoom: model.canZoomLoupe,
            description: LoupeText.description(of: item)
        )
    }

    /// The photo in memory, unless it belongs to another file.
    private func loadedPhoto(of item: MediaItem) -> LoadedPhoto? {
        loaded.flatMap { $0.item.id == item.id && $0.item.isSameFile(as: item) ? $0 : nil }
    }

    /// Below the photo and not over it.
    private func messageLine(_ message: String) -> some View {
        HStack(spacing: 12) {
            Text(message)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let problem, LoupeText.canTryAgain(after: problem.error) {
                Button("Try Again") {
                    self.problem = nil
                    attempt += 1
                }
                .controlSize(.small)
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: messageHeight)
    }

    private func message(for item: MediaItem?) -> String? {
        guard let item, let problem, problem.item.id == item.id, problem.item.isSameFile(as: item) else {
            return nil
        }
        return LoupeText.message(for: problem.error)
    }

    // MARK: - Loading

    private func pixels(in size: CGSize) -> PixelSize? {
        let area = LoupeLayout.photoArea(in: size)
        return PixelSize(width: Int(area.width * displayScale), height: Int(area.height * displayScale))
    }

    private func request(_ item: MediaItem?, _ neighbors: (next: Int64?, previous: Int64?)) -> Request {
        Request(
            item: item,
            next: neighbors.next.flatMap { contents.loadedItems[$0] },
            previous: neighbors.previous.flatMap { contents.loadedItems[$0] },
            box: box,
            isZoomed: model.loupe?.isZoomed == true,
            attempt: attempt
        )
    }

    private struct ThumbnailRequest: Equatable {
        let itemID: Int64?
        let isNeeded: Bool
    }

    private func thumbnailRequest(_ item: MediaItem?) -> ThumbnailRequest {
        ThumbnailRequest(
            itemID: item?.id, isNeeded: item.map { model.thumbnailStates[$0.id] == nil } ?? false
        )
    }

    private func load(_ request: Request) async {
        guard let item = request.item, let box = request.box,
              let photos = model.environment?.largePhotos else {
            return
        }
        do {
            // Also at 100%, because this one is there sooner. It loads the neighbors
            // ahead too.
            let fitting = try await photos.show(
                item, fitting: box, next: request.next, previous: request.previous
            )
            if !request.isZoomed || loadedPhoto(of: item)?.photo.isFullSize != true {
                show(fitting, of: item)
            }
            if request.isZoomed, !fitting.isFullSize {
                show(try await photos.fullSize(of: item), of: item)
            }
        } catch is CancellationError {
            // Another photo is shown by now.
        } catch {
            guard !Task.isCancelled else {
                return
            }
            // Anything else is an error of the catalog.
            problem = Problem(item: item, error: error as? LargePhotoError ?? .unreadable)
            // If only 100% failed, the user can still go back to the whole photo.
            if loadedPhoto(of: item) == nil {
                model.loupe?.failedItem = item
            }
        }
    }

    private func show(_ photo: LargePhoto, of item: MediaItem) {
        guard !Task.isCancelled else {
            return
        }
        loaded = LoadedPhoto(item: item, photo: photo, image: photo.makeCGImage())
        problem = nil
        // Every change of `loupe` updates all views that read it.
        if model.loupe?.failedItem != nil {
            model.loupe?.failedItem = nil
        }
    }
}

/// Keeps the thumbnail that was decoded last, because SwiftUI asks for it with every
/// update. A class, so that it can be changed during one.
@MainActor
private final class DecodedThumbnail {
    private var data: Data?
    private var image: CGImage?

    func image(from data: Data) -> CGImage? {
        if self.data != data {
            self.data = data
            image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return image
    }
}

#if DEBUG
/// Loupe view with one of the made-up photos, by its name.
@MainActor
private func loupePreview(_ name: String, isZoomed: Bool = false) -> some View {
    let model = PreviewFixtures.makeModel()
    let ids = model.folderContents?.snapshot.itemIDs ?? []
    model.selectItem(ids.first { model.folderContents?.loadedItems[$0]?.displayName == name })
    model.loupe = LoupeState(isZoomed: isZoomed)
    return FolderContentsView(model: model, snapshot: PreviewFixtures.snapshot())
        .frame(width: 1_000, height: 720)
}

#Preview("Photo") { loupePreview("beach.jpg") }

#Preview("100%") { loupePreview("beach.jpg", isZoomed: true) }

#Preview("Video") { loupePreview("clip.mkv") }

#Preview("Missing") { loupePreview("missing.jpg") }

#Preview("Nothing selected") { loupePreview("") }
#endif
