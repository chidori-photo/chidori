import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-facing failures for color-label actions.
extension AppModel {
    enum LabelActionError: Error, Equatable, Sendable {
        case folderNotFound
        case itemMoved
        /// The same for one or more of several selected items.
        case itemsMoved
        /// So many are selected.
        case tooManyItems(Int)
        case failed

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "That folder is no longer in the catalog. Choose another folder."
            case .itemMoved:
                return "That photo or video has moved or changed. Select it again and set its color label once more."
            case .itemsMoved:
                return "Some of the selected photos and videos have moved or changed, so none got the color label. Check the selection and set it once more."
            case .tooManyItems(let count):
                return "\(count.formatted()) photos and videos are selected, but chidori labels at most \(AppModel.labelLimit.formatted()) at once. None got the color label. Select fewer."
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
    /// - Returns: How many of the folders have the label now.
    @discardableResult
    func setFolderLabel(_ label: Label?, for folderIDs: [Int64]) async -> Int {
        guard !isUpdatingLabel, let environment else {
            return 0
        }
        isUpdatingLabel = true
        defer { isUpdatingLabel = false }
        // As before a change to photos (`changePhotos`), which this isn't.
        undoReport = nil
        keywordNotice = nil
        let service = environment.setFolderColorLabel
        // Returns the error instead of throwing it, because the folders saved before
        // count too.
        let write = Task.detached(priority: .userInitiated) {
            () -> ([Folder], LabelActionError?) in
            var saved: [Folder] = []
            do {
                for id in folderIDs {
                    saved.append(try service.execute(folderID: id, label: label))
                }
                return (saved, nil)
            } catch CatalogError.folderNotFound {
                return (saved, .folderNotFound)
            } catch {
                return (saved, .failed)
            }
        }
        // Quitting waits for this one (`canQuit`).
        let labeling = Task {
            if await write.value.1 == nil {
                // Here and not below: once chidori stays open after all, this could take
                // away the message that it stays open for.
                labelError = nil
            } else {
                quitting?.hasOtherFailure = true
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
            labeledFolderLast = true
        }
        if let failure {
            setLabelError(failure)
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
        await setLabel(label, for: itemsToLabel)
    }

    /// Labels these items and updates the loaded ones that the grid and the filmstrip
    /// show. Whatever the user selects meanwhile gets no label.
    ///
    /// - Parameter seen: The only item, as the user saw it. Nil for the loaded ones as they are now.
    private func setLabel(_ label: Label?, for target: MediaSelection, seen: MediaItem? = nil) async {
        guard !target.isEmpty, let environment, canChangePhotos else {
            return
        }
        let selected = target.itemIDs
        guard selected.count <= Self.labelLimit else {
            setLabelError(.tooManyItems(selected.count))
            return
        }
        isUpdatingLabel = true
        defer { isUpdatingLabel = false }
        guard let contents = folderContents else {
            await afterEarlierChanges {
                $0.failedChangeCount += 1
                await $0.refuseLabel(of: selected.count, using: environment)
            }.value
            return
        }
        // A label is for the photos that the window shows, so their details go to the
        // catalog too. Of the others it needs only the IDs, also of the active one: its
        // details may still be on their way, but the user knows which photo it is.
        let shown = seen.map { [$0] } ?? selected.compactMap { contents.loadedItems[$0] }
        switch contents.opened {
        case .folder(let folder):
            let unseen = UnseenMediaItems(
                ids: selected.subtracting(shown.map(\.id)),
                in: FolderContents(folder: folder, snapshot: contents.snapshot, items: []))
            await afterEarlierChanges {
                await $0.setLabel(label, shown: shown, unseen: unseen, count: selected.count, using: environment)
            }.value
        case .collection:
            // An item that stands for another photo by now has mostly left its folder. In a smart
            // collection nothing tells that, so what was read on selecting it counts, as for
            // keywords.
            let photos = photosAsSelected(selected, seen: shown)
            await afterEarlierChanges {
                await $0.setLabel(
                    label, shown: photos.items(), unseen: nil, count: selected.count, selected: photos,
                    using: environment)
            }.value
        }
    }

    /// - Parameter photos: What was selected in a smart collection. If the label is refused, they
    ///   count as the window shows them from then on.
    private func setLabel(
        _ label: Label?, shown: [MediaItem], unseen: UnseenMediaItems?, count: Int,
        selected photos: PhotosToKeyword? = nil, using environment: AppEnvironment
    ) async {
        func refuse() async {
            await refuseLabel(of: count, selected: photos, known: shown, using: environment)
        }
        // One was gone when it was selected.
        guard unseen != nil || shown.count == count else {
            failedChangeCount += 1
            await refuse()
            return
        }
        do {
            let updated = try await changePhotos(using: environment) {
                try $0.setColorLabels(shown, unseen: unseen, label: label)
            }
            for item in updated {
                labelsSetDuringLoad.updateValue(item.colorLabel, forKey: item.id)
            }
            // A read that is still running has the old label. It doesn't replace
            // what is shown here.
            showReadItems(updated.filter { isLoadedOrLoading($0.id) })
            labelError = nil
            await filterAfterChange(.labels)
            // Only now, so that it is said together with what the filter selects.
            if undoState.isAfterEmptyChange {
                reportEmptyChange(UndoText.alreadyLabeled(label, count))
            } else {
                say(ColorLabelText.changed(label, KeywordText.photos(count)))
            }
        } catch let error as CatalogError {
            switch error {
            case .mediaItemMoved, .mediaItemNotFound:
                // Matching gave an item another place, or removed it because an
                // older item belongs to this photo.
                await refuse()
            default:
                setLabelError(.failed)
            }
        } catch {
            setLabelError(.failed)
        }
    }

    /// A label for many photos that waits for the user's answer.
    struct LabelToConfirm: Equatable {
        let label: Label?
        let selection: MediaSelection

        var title: String {
            let count = "\(selection.count.formatted()) photos and videos"
            return label.map { "Set the color label \(ColorLabelText.name(for: $0)) for \(count)?" }
                ?? "Remove the color labels of \(count)?"
        }
    }

    /// Whether a label or keywords for so many photos need a question first.
    func asksBeforeChanging(_ count: Int, hasUnseen: Bool) -> Bool {
        count >= 100 || count > 1 && hasUnseen
    }

    /// Labels the selection, but asks first if that reaches many photos, or some
    /// that the user never scrolled to. One click on a selected photo keeps the others
    /// selected, so it is easy to forget them.
    func chooseSelectedItemLabel(_ label: Label?) async {
        let selection = itemsToLabel
        let hasUnseen = selection.itemIDs.contains { folderContents?.loadedItems[$0] == nil }
        if asksBeforeChanging(selection.count, hasUnseen: hasUnseen), selection.count <= Self.labelLimit {
            labelToConfirm = LabelToConfirm(label: label, selection: selection)
        } else {
            await setSelectedItemLabel(label)
        }
    }

    /// What choosing a label in a context menu or the open menu bar does. If other photos are
    /// selected by now, the title named other ones, so nothing changes. For a photo that wasn't
    /// selected, the selection doesn't matter.
    func chooseLabel(_ label: Label?, for photos: PhotosInMenu) async {
        guard photos.areSelected else {
            // An item can stand for another photo by now, which the catalog then refuses.
            await setLabel(label, for: photos.selection, seen: photos.clicked)
            return
        }
        let photos = photos.selection
        guard photos.itemIDs == itemsToLabel.itemIDs else {
            setLabelError(photos.count == 1 ? .itemMoved : .itemsMoved)
            return
        }
        await chooseSelectedItemLabel(label)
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
        await setLabel(confirmed.label, for: confirmed.selection)
    }

    /// Refuses a label because the window doesn't show a selected photo as it is
    /// now, and shows that. An item that stands for another photo by then is
    /// deselected (`showReadItems` and `updateSelection`).
    ///
    /// `isUpdatingLabel` stays set until the selected photos have been read again, so
    /// the next label is for what the window shows by then.
    ///
    /// - Parameters:
    ///   - photos: What was selected in a smart collection.
    ///   - known: What those photos were then, as far as it is known.
    private func refuseLabel(
        of count: Int, selected photos: PhotosToKeyword? = nil, known: [MediaItem] = [],
        using environment: AppEnvironment
    ) async {
        await unlessQuitting {
            if let photos {
                await $0.readRefusedItems(photos, known: known, using: environment)
                return
            }
            await $0.loadLibrary(using: environment, refreshing: .everything)
            await $0.readSelectedItems(using: environment)
            await $0.waitForAnswer(to: $0.filtering.request)
        }
        setLabelError(count == 1 ? .itemMoved : .itemsMoved)
    }

    /// Returns contents that a library load read, with the color labels that
    /// were set since it started.
    ///
    /// Reading again instead, as `selectFolder` does, could go on for as long as
    /// the user keeps labeling photos. Only labels need this: everything else
    /// that changes in the catalog comes from a rescan or an index job, and
    /// those load the library again when they are done.
    func withLabelsSetDuringLoad(_ contents: ReadPhotos) -> ReadPhotos {
        guard !labelsSetDuringLoad.isEmpty || !foldersLabeledDuringLoad.isEmpty else {
            return contents
        }
        let opened = switch contents.opened {
        case .folder(let folder): OpenedSource.folder(withLabelSetDuringLoad(folder))
        case .collection: contents.opened
        }
        return ReadPhotos(
            opened: opened,
            snapshot: contents.snapshot,
            items: contents.items.map { item in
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
