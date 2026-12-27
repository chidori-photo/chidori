import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Why the open folder or smart collection shows no photos, and where there are some.
enum EmptyFolder: Equatable {
    /// Nobody knows yet what is in it.
    case notReadYet
    /// It has none of its own, but its indexed subfolders do, and they aren't shown.
    case photosInSubfolders
    /// The rules of the smart collection find none.
    case noPhotoFits
    /// `subfolders` is how much of what is inside it is indexed, or nil if nothing is.
    case noPhotos(subfolders: FolderMark?, showsSubfolders: Bool)

    @MainActor
    init(_ contents: OpenFolderContents, in model: AppModel) {
        guard let folder = contents.folder else {
            self = .noPhotoFits
            return
        }
        let showsSubfolders = contents.snapshot.population.includesSubfolders
        if folder.wasNeverFinished {
            self = .notReadYet
        } else if contents.hasPhotosInSubfolders == true, !showsSubfolders {
            self = .photosInSubfolders
        } else {
            let mark = model.folderList.marks.markOfSubfolders(of: folder)
            let subfolders: FolderMark? = switch mark {
            // The job is paused, and nobody knows when it goes on.
            case .waiting(.nothing) where !model.isIndexing: .notIndexed
            case .waiting(.some) where !model.isIndexing: .partlyIndexed
            default: mark
            }
            self = .noPhotos(subfolders: subfolders, showsSubfolders: showsSubfolders)
        }
    }

    /// Whether Index Folder would find more, and nothing does it already.
    var hasMoreToIndex: Bool {
        switch self {
        case .noPhotos(.notIndexed, _), .noPhotos(.partlyIndexed, _): true
        case .noPhotos, .noPhotoFits, .notReadYet, .photosInSubfolders: false
        }
    }

    var text: String {
        switch self {
        case .notReadYet:
            return "No items indexed yet."
        case .noPhotoFits:
            return CollectionText.noPhotoFits
        case .photosInSubfolders:
            return "The photos are in the subfolders."
        case .noPhotos(let subfolders, let showsSubfolders):
            let hasIndexed: Bool
            let rest: String?
            switch subfolders {
            case .notIndexed: (hasIndexed, rest) = (false, "Its subfolders aren't indexed yet.")
            case .partlyIndexed: (hasIndexed, rest) = (true, "Some of its subfolders aren't indexed yet.")
            case .waiting(.nothing): (hasIndexed, rest) = (false, "Its subfolders are still being indexed.")
            case .waiting(.some): (hasIndexed, rest) = (true, "Some of its subfolders are still being indexed.")
            default: (hasIndexed, rest) = (true, nil)
            }
            let start = showsSubfolders && hasIndexed
                ? "No photos or videos in this folder or its indexed subfolders."
                : "No photos or videos in this folder."
            return [start, rest].compactMap { $0 }.joined(separator: " ")
        }
    }
}

/// Stands in place of the photos if there are none.
struct EmptyFolderText: View {
    let model: AppModel
    let contents: OpenFolderContents
    /// Whether the button has the keyboard.
    @FocusState private var hasKeyboard: Bool
    /// Whether the user pressed it with a key and hasn't gone elsewhere since.
    @State private var wasPressedWithKey = false

    var body: some View {
        let empty = EmptyFolder(contents, in: model)
        VStack(spacing: 12) {
            Text(empty.text)
            if empty == .photosInSubfolders {
                Button(FolderSortText.showsSubfolders) {
                    wasPressedWithKey = hasKeyboard
                    Task { await model.setShowsSubfolders(true) }
                }
                .disabled(model.isUpdatingSort)
                .focused($hasKeyboard)
                .accessibilityHint(FolderSortText.showsSubfoldersHint)
            } else if empty.hasMoreToIndex, canIndex, let folder = contents.folder,
                      let action = model.folderList.indexAction(for: [folder.id]) {
                LibraryStatusButton(model: model, control: .start(action))
            }
        }
        .font(.role(.explanation))
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(16)
        // Every folder has a view of its own, so this is when it opens.
        .onAppear { Announcement.post(empty.text) }
        .onChange(of: hasKeyboard) { _, hasKeyboard in
            // It also loses the keyboard when it goes, but then there are photos.
            if !hasKeyboard, model.openContents?.snapshot.isEmpty == true {
                wasPressedWithKey = false
            }
        }
        .onDisappear {
            // The photos that come instead are what the user goes on with. They are in the
            // window only after this update.
            if wasPressedWithKey, model.openContents?.source == contents.source {
                Task { model.panels?.barWithKeyboardDidHide() }
            }
        }
    }

    /// Without the volume, only the message about that says what to do.
    private var canIndex: Bool {
        model.currentSnapshot?.volumeStatus?.availability != .unavailable
    }
}

#if DEBUG
#Preview("Without photos") {
    let model = PreviewFixtures.makeModel(selection: .emptyFolder)
    if let contents = model.openContents {
        EmptyFolderText(model: model, contents: contents)
            .frame(width: 420, height: 200)
    }
}

#Preview("Photos in subfolders") {
    let model = PreviewFixtures.makeModel(selection: .emptyFolder)
    if let contents = model.openContents, let folder = contents.folder {
        EmptyFolderText(model: model, contents: contents.with(folder, hasPhotosInSubfolders: true))
            .frame(width: 420, height: 200)
    }
}
#endif
