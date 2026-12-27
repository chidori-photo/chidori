import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-facing failures for color-label actions.
extension AppModel {
    enum FolderLabelError: Error, Equatable, Sendable {
        case notFound
        case failed

        var userMessage: String {
            switch self {
            case .notFound: "That folder is no longer in the catalog. Choose another folder."
            case .failed: "Couldn't update the color label of the folder. Try again."
            }
        }
    }

    enum LabelActionError: Error, Equatable, Sendable {
        case nothingSelected
        case itemMoved
        /// The same for one or more of several selected items.
        case itemsMoved
        /// So many are selected.
        case tooManyItems(Int)
        /// With a filter, one change locks the next (`canChangePhotos`).
        case stillChanging
        case failed

        /// Whether a change didn't happen that the user counts on. The others say at once why a key
        /// does nothing.
        var isFailure: Bool {
            switch self {
            case .nothingSelected, .tooManyItems, .stillChanging: false
            case .itemMoved, .itemsMoved, .failed: true
            }
        }

        var userMessage: String {
            switch self {
            case .nothingSelected:
                return KeywordText.selectFirst
            case .itemMoved:
                return "That photo or video has moved or changed. Select it again and set its color label once more."
            case .itemsMoved:
                return "Some of the selected photos and videos have moved or changed, so none got the color label. Check the selection and set it once more."
            case .tooManyItems(let count):
                return "\(count.formatted()) photos and videos are selected, but chidori labels at most \(AppModel.labelLimit.formatted()) at once. None got the color label. Select fewer."
            case .stillChanging:
                return "An earlier change to the photos wasn't finished yet, so no color label changed. Try again."
            case .failed:
                return "Couldn't update the color label. Try again."
            }
        }
    }

    /// Sets or clears the color label of folders, one after the other. Stops at the
    /// first one that fails. Catalog I/O runs off the main actor.
    ///
    /// The tree and the open folder show the labels at the end, all at once: each change
    /// builds the list of all folders anew.
    ///
    /// This doesn't wait for changes to photos, nor they for this. So the messages about photos
    /// stay, and theirs leave the one about a folder.
    ///
    /// - Returns: How many of the folders have the label now.
    @discardableResult
    func setFolderLabel(_ label: Label?, for folderIDs: [Int64]) async -> Int {
        guard !isUpdatingLabel, let environment else {
            return 0
        }
        isUpdatingLabel = true
        defer { isUpdatingLabel = false }
        folderLabelCount += 1
        let service = environment.setFolderColorLabel
        // Returns the error instead of throwing it, because the folders saved before
        // count too.
        let write = Task.detached(priority: .userInitiated) {
            () -> ([Folder], FolderLabelError?) in
            var saved: [Folder] = []
            do {
                for id in folderIDs {
                    saved.append(try service.execute(folderID: id, label: label))
                }
                return (saved, nil)
            } catch CatalogError.folderNotFound {
                return (saved, .notFound)
            } catch {
                return (saved, .failed)
            }
        }
        // Quitting waits for this one (`canQuit`).
        let labeling = Task {
            if await write.value.1 != nil {
                quitting?.hasOtherFailure = true
            } else if quitting == nil {
                // Otherwise chidori can stay open because of this message.
                folderLabelError = nil
            }
            folderLabeling = nil
        }
        folderLabeling = labeling
        await labeling.value
        let (saved, failure) = await write.value
        if !saved.isEmpty {
            for folder in saved {
                foldersLabeledDuringLoad[folder.id] = folder
            }
            let savedIDs = saved.map(\.id)
            await changeFolderList { $0.settingColorLabel(label, of: savedIDs) }
            if let contents = folderContents,
               let folder = saved.first(where: { contents.source == .folder($0.id) }) {
                folderContents = contents.with(folder)
            }
            newestFolderLabel = folderLabelCount
        }
        if let failure {
            folderLabelError = failure
            folderLabelErrorSequence += 1
        }
        return saved.count
    }

    /// So many items can get a label or keywords at once. Their details are in memory
    /// meanwhile.
    nonisolated static let labelLimit = 100_000

    /// What a label goes to: the selection, but in Loupe view only the photo shown.
    /// The others aren't in sight there.
    var itemsToLabel: MediaSelection {
        loupe == nil ? selection : MediaSelection(selectedItemID)
    }

    /// The details of the active photo may still be on their way. It can be seen already.
    var canLabelSelectedItem: Bool {
        selectedItemID != nil && canChangePhotos
    }

    /// Sets or clears the color label of all `itemsToLabel`, or of none.
    func setSelectedItemLabel(_ label: Label?) async {
        await setLabel(label, for: itemsToLabel)?.value
    }

    /// Labels these items and updates the loaded ones that the grid and the filmstrip
    /// show. Whatever the user selects meanwhile gets no label.
    ///
    /// - Parameter clicked: See `photosToChange`.
    /// - Returns: The change, which waits for the earlier ones, or nil if there is none.
    private func setLabel(
        _ label: Label?, for target: MediaSelection, clicked: MediaItem? = nil
    ) -> Task<Void, Never>? {
        guard let environment, canLabelOrSayWhy() else {
            return nil
        }
        guard !target.isEmpty else {
            setLabelError(.nothingSelected)
            return nil
        }
        guard target.count <= Self.labelLimit else {
            setLabelError(.tooManyItems(target.count))
            return nil
        }
        let photos = photosToChange(target, clicked: clicked)
        return afterEarlierChanges { await $0.setLabel(label, for: photos, using: environment) }
    }

    private func canLabelOrSayWhy() -> Bool {
        guard canChangePhotos else {
            // While another folder opens, the photos are about to go.
            if !isLeavingFolder {
                setLabelError(.stillChanging)
            }
            return false
        }
        // About something the user did before. Not once the label is saved: with quick keys, that
        // could take away why an earlier one was refused.
        labelError = nil
        return true
    }

    private func setLabel(_ label: Label?, for photos: PhotosToChange, using environment: AppEnvironment) async {
        let items = await photos.items()
        do {
            let updated = try await changePhotos(using: environment) {
                // In here, so that it counts as a change that failed.
                guard items.count == photos.count else {
                    throw CatalogError.mediaItemNotFound(0)
                }
                return try $0.setColorLabels(items, label: label)
            }
            for item in updated {
                labelsSetDuringLoad.updateValue(item.colorLabel, forKey: item.id)
            }
            // A read that is still running has the old label. It doesn't replace
            // what is shown here.
            showReadItems(updated.filter { isLoadedOrLoading($0.id) })
            await filterAfterChange(.labels)
            // Only now, so that it is said together with what the filter selects.
            if undoState.isAfterEmptyChange {
                reportEmptyChange(UndoText.alreadyLabeled(label, photos.count, labels: labelText))
            } else {
                say(labelText.changed(label, KeywordText.photos(photos.count)))
            }
        } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
            // Matching gave an item another place, or removed it because an older item belongs to
            // this photo.
            await unlessQuitting { await $0.readRefusedItems(photos, known: items, using: environment) }
            setLabelError(photos.count == 1 ? .itemMoved : .itemsMoved)
        } catch {
            setLabelError(.failed)
        }
    }

    /// A label for many photos that waits for the user's answer.
    struct LabelToConfirm: Equatable {
        let label: Label?
        let selection: MediaSelection
        /// Whether the next photo follows.
        var goesOn = false

        func title(_ labels: ColorLabelText) -> String {
            let count = "\(selection.count.formatted()) photos and videos"
            return label.map { "Set the color label \(labels.quoted($0)) for \(count)?" }
                ?? "Remove the color labels of \(count)?"
        }
    }

    /// Whether a label or rating for so many photos, or taking a keyword away from them, needs a
    /// question first. Adding keywords doesn't, because it overwrites nothing (decision 0021).
    func asksBeforeChanging(_ count: Int, hasUnseen: Bool) -> Bool {
        count >= 100 || count > 1 && hasUnseen
    }

    /// Labels the selection, but asks first if that reaches many photos, or some
    /// that the user never scrolled to. One click on a selected photo keeps the others
    /// selected, so it is easy to forget them.
    ///
    /// - Parameter goesOn: Whether the next photo is selected then, without waiting until the label
    ///   is saved.
    func chooseSelectedItemLabel(_ label: Label?, goesOn: Bool = false) async {
        guard canLabelOrSayWhy() else {
            return
        }
        let selection = itemsToLabel
        let hasUnseen = selection.itemIDs.contains { folderContents?.loadedItems[$0] == nil }
        if asksBeforeChanging(selection.count, hasUnseen: hasUnseen), selection.count <= Self.labelLimit {
            // The question that is open already stays, because its button does what its title says.
            if labelToConfirm == nil {
                labelToConfirm = LabelToConfirm(label: label, selection: selection, goesOn: goesOn)
            }
        } else if let change = setLabel(label, for: selection) {
            if goesOn {
                OtherPhotoMenuItems.step(forward: true, in: self)
            }
            await change.value
        }
    }

    /// What choosing a label in a context menu or the open menu bar does. If other photos are
    /// selected by now, the title named other ones, so nothing changes. For a photo that wasn't
    /// selected, the selection doesn't matter.
    ///
    /// - Parameter photos: Nil if the menu bar named none.
    func chooseLabel(_ label: Label?, for photos: PhotosInMenu?, goesOn: Bool = false) async {
        guard let photos else {
            await chooseSelectedItemLabel(label, goesOn: goesOn)
            return
        }
        guard photos.areSelected else {
            // An item can stand for another photo by now, which the catalog then refuses.
            await setLabel(label, for: photos.selection, clicked: photos.clicked)?.value
            return
        }
        guard photos.selection.itemIDs == itemsToLabel.itemIDs else {
            setLabelError(photos.count == 1 ? .itemMoved : .itemsMoved)
            return
        }
        await chooseSelectedItemLabel(label, goesOn: goesOn)
    }

    /// Why photos can't get a label for the moment, or nil if they can.
    var whyLabelingIsOff: String? {
        guard !canChangePhotos else {
            return nil
        }
        return isLeavingFolder ? whatIsOpening : KeywordText.stillChanging
    }

    /// Sets the label that the user was asked about, unless a check changed the
    /// selection meanwhile. Then the question named another number of photos.
    ///
    /// The menu bar can open Loupe view while the question is open. The answer is still
    /// about the photos that the question named, not about the one shown by then.
    func confirmLabel(_ confirmed: LabelToConfirm) async {
        guard confirmed.selection.itemIDs == selection.itemIDs else {
            setLabelError(.itemsMoved)
            return
        }
        guard let change = setLabel(confirmed.label, for: confirmed.selection) else {
            return
        }
        if confirmed.goesOn {
            stepToPhoto(forward: true)
        }
        await change.value
    }

    /// Returns contents that a library load read, with the color labels, ratings and keywords
    /// that were set since it started. Without the photos that may have lost all keywords, which
    /// their cells read again.
    ///
    /// Reading again instead, as `selectFolder` does, could go on for as long as
    /// the user keeps labeling photos. Only these need this: everything else
    /// that changes in the catalog comes from a rescan or an index job, and
    /// those load the library again when they are done.
    func withLabelsSetDuringLoad(_ contents: ReadPhotos) -> ReadPhotos {
        guard !labelsSetDuringLoad.isEmpty || !ratingsSetDuringLoad.isEmpty || !keywordsChangedDuringLoad.isEmpty
                || !foldersLabeledDuringLoad.isEmpty else {
            return contents
        }
        let opened = switch contents.opened {
        case .folder(let folder): OpenedSource.folder(withLabelSetDuringLoad(folder))
        case .collection: contents.opened
        }
        return ReadPhotos(
            opened: opened,
            snapshot: contents.snapshot,
            items: contents.items.compactMap(keywordsChangedDuringLoad.updated).map { item in
                let item = ratingsSetDuringLoad[item.id].map(item.withRating) ?? item
                guard let label = labelsSetDuringLoad[item.id] else {
                    return item
                }
                return item.withColorLabel(label)
            },
            hasPhotosInSubfolders: contents.hasPhotosInSubfolders
        )
    }

    func withLabelSetDuringLoad(_ folder: Folder) -> Folder {
        guard let labeled = foldersLabeledDuringLoad[folder.id] else {
            return folder
        }
        // `Folder` is a struct, so this changes a copy.
        var folder = folder
        folder.setColorLabel(labeled.colorLabel)
        return folder
    }

    /// Records a failure, instead of what an earlier change did, and advances the
    /// announcement token so repeating the same failure is announced again.
    private func setLabelError(_ error: LabelActionError) {
        labelError = error
        undoReport = nil
        keywordNotice = nil
        labelErrorSequence += 1
    }
}
