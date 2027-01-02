import SwiftUI
import ChidoriDomain
import ChidoriServices

/// One item of the Library menu.
struct LibraryMenuItem {
    let title: String
    /// Nil if the item has nothing to act on.
    let control: LibraryStatusControl?
    var shortcut: KeyboardShortcut?
}

/// The indexing actions, which the toolbar, the messages and the menus share.
extension AppModel {
    /// What the window says about the index and offers now, or nil without a root folder.
    var libraryStatus: LibraryStatus? {
        guard let snapshot = currentSnapshot, let coverage = snapshot.coverage else {
            return nil
        }
        return LibraryStatus(
            coverage: coverage,
            volume: shownVolume,
            isIndexing: isIndexing,
            isRescanning: isRescanning,
            progress: indexProgress,
            selection: selectionIndexAction,
            check: folderCheck,
            rescannedFolder: rescannedFolderName,
            volumeKind: snapshot.volumeStatus?.identity.kind ?? .network,
            connecting: volume.connecting
        )
    }

    /// Whether the volume is there, away, or doesn't answer.
    var shownVolume: VolumeAvailability {
        let found = currentSnapshot?.volumeStatus?.availability ?? .available
        return found == .available && volume.watch.isSilent ? .noAnswer : found
    }

    /// The message about the volume, or nil while there is nothing to say.
    var volumeMessage: String? {
        switch shownVolume {
        case .available:
            nil
        case .unavailable:
            libraryStatus?.text
        case .noAnswer:
            LibrarySummaryText.volumeText(.noAnswer, of: currentSnapshot?.volumeStatus?.identity.kind ?? .network)
        }
    }

    /// What helps while the library's volume is away: Connect for a network volume. macOS
    /// connects no drive, so for one chidori can only look again.
    var volumeControl: LibraryStatusControl {
        currentSnapshot?.volumeStatus?.identity.kind == .local ? .checkVolume : .connect
    }

    /// The line in the toolbar below the open folder's name.
    var librarySubtitle: String {
        let snapshot = currentSnapshot
        return LibrarySummaryText.subtitle(
            job: snapshot?.coverage?.activeJob,
            volume: shownVolume,
            isIndexing: isIndexing,
            progress: indexProgress,
            mark: openFolder.map { folderList.marks.mark(for: $0) },
            missesFolders: namedSource?.source.collectionID != nil && snapshot?.coverage?.isPartial == true,
            photos: shownContents.flatMap(LibrarySummaryText.photosText),
            includesSubfolders: shownContents?.snapshot.population.includesSubfolders ?? false
        )
    }

    /// Opens the details, which hang on their button. So a toolbar that the user has hidden comes
    /// back. In full screen, macOS leaves it where it is.
    func showDetails() {
        panels?.showToolbar()
        problems.showDetails()
    }

    /// Whether the symbol of the details turns: while the NAS is being read for an index job,
    /// an opened folder or a check for changes, or the catalog is being backed up
    /// (`LibraryWork.isWorking`).
    var isWorking: Bool { libraryWork.isWorking(on: folderCheck) || isBackingUpCatalog }

    /// Tells macOS whether chidori is at work, so that it isn't slowed down while nobody can see
    /// it (decision 0026). There is one activity for everything that goes on at the same time,
    /// also while a check only waits to go on.
    func updateWorkActivity() {
        guard libraryWork.keepsSystemAtWork || isBackingUpCatalog else {
            workActivity = nil
            return
        }
        if workActivity == nil {
            workActivity = environment?.workActivity?.begin()
        }
    }

    /// Tells the Dock icon how the index job is doing. While one runs, that is with each new
    /// snapshot, right after `indexProgress`.
    func updateDockProgress() {
        guard let dockProgress else {
            return
        }
        guard !isIndexing else {
            dockProgress.show(indexProgress.map { .running($0) } ?? .starting)
            return
        }
        // If the catalog couldn't be read, nobody knows how the job is, and the icon stays as it is.
        guard let currentSnapshot else {
            return
        }
        switch currentSnapshot.coverage?.activeJob?.status {
        case .interrupted:
            dockProgress.show(.paused)
        // Read before the job ended. The next snapshot says how it did.
        case .running:
            break
        case .queued, .completed, nil:
            dockProgress.show(.over)
        }
    }

    /// Whether the action can be started now.
    func canPerform(_ control: LibraryStatusControl) -> Bool {
        guard let status = libraryStatus else {
            return false
        }
        switch control {
        case .connect:
            // Also while an index job still waits for the volume that is gone.
            let shown = currentSnapshot?.volumeStatus
            // `volume` first, because it reports its changes, to the Library menu too.
            return (volume.availability ?? shown?.availability) == .unavailable && shown?.identity.kind == .network
                && volume.connecting != .connecting
        case .pause, .checkVolume, .stopRescan, .stopFolderCheck, .stopReading:
            return status.controls.contains(control)
        case .resume, .abandon:
            return status.controls.contains(control) && libraryWork.allows(.indexJob)
        case .retryFailed:
            return status.offersRetry && status.canStartIndexing && libraryWork.allows(.indexJob)
        case .start(.checkFolders):
            return whyFolderCheckIsOff == nil
        case .start(let action):
            guard status.canStartIndexing, libraryWork.allows(.indexJob) else {
                return false
            }
            switch action {
            case .indexFolders, .chooseFolders, .indexEverything, .reindexEverything, .checkFolders:
                return true
            case .indexRemaining:
                // Only while there is something left.
                return status.controls.contains(control) || status.more.contains(action)
            case .checkForChanges:
                // Already checking; Stop ends that first. Reading photos makes room by itself.
                return libraryWork.allows(.checkAllFolders)
                    && (folderCheck == nil || folderCheck == .onlyReadingPhotos)
                    && (status.controls.contains(control) || status.more.contains(action))
            }
        }
    }

    /// Starts an action, or asks first unless the user has confirmed it.
    ///
    /// The question and the folder picker take the place of the details.
    func perform(_ control: LibraryStatusControl, isConfirmed: Bool = false) {
        // A rescan, for example, can start while a menu or a question is open.
        guard canPerform(control) else {
            if !libraryWork.allows(.indexJob) {
                indexingError = .busy
            }
            return
        }
        switch control {
        case .pause:
            cancelIndexing()
        case .stopRescan:
            Task { await changeChecks?.stop(.allFolders) }
        case .stopFolderCheck:
            Task { await changeChecks?.stop(.chosenFolders) }
        case .stopReading:
            Task { await changeChecks?.stop(.onlyReading) }
        case .resume:
            Task { await resumeIndexing() }
        case .abandon:
            if isConfirmed {
                Task { await abandonIndexing() }
            } else {
                problems.detailsRequest = nil
                isConfirmingAbandon = true
            }
        case .checkVolume:
            Task { await checkVolume() }
        case .connect:
            // At once, so that it can't be chosen twice.
            Task.immediate { await connectVolume() }
        case .retryFailed:
            Task { await retryFailedFolders() }
        case .start(let action) where action.needsConfirmation && !isConfirmed:
            problems.detailsRequest = nil
            actionToConfirm = action
        case .start(let action):
            if action == .chooseFolders { problems.detailsRequest = nil }
            Task { await action.perform(on: self) }
        }
    }

    /// What Index Folder does with the folders selected in the tree.
    var selectionIndexAction: LibraryIndexAction? {
        folderList.indexAction(for: selectedFolderIDs)
    }

    /// What Check Folder for Changes does with the folders selected in the tree.
    var selectionCheckAction: LibraryIndexAction? {
        folderList.checkAction(for: selectedFolderIDs)
    }

    /// The Library menu, in groups that a line separates.
    var libraryMenu: [[LibraryMenuItem]] {
        func item(
            _ control: LibraryStatusControl,
            _ shortcut: KeyboardShortcut? = nil
        ) -> LibraryMenuItem {
            LibraryMenuItem(title: control.title, control: control, shortcut: shortcut)
        }
        // These two take turns, like Play and Pause.
        let isResumable = libraryStatus?.controls.contains(.resume) == true
        // The same goes for a library where nothing is indexed yet.
        let hasIndexed = (currentSnapshot?.coverage?.indexedFolderCount ?? 0) > 0
        return [
            [
                LibraryMenuItem(
                    title: selectionIndexAction?.folderTitle ?? "Index Folder",
                    control: selectionIndexAction.map { .start($0) },
                    shortcut: KeyboardShortcut("i", modifiers: .command)
                ),
                item(.start(.chooseFolders), KeyboardShortcut("i", modifiers: [.command, .shift])),
                item(.start(.indexRemaining)),
                item(.start(hasIndexed ? .reindexEverything : .indexEverything)),
            ],
            [
                item(isResumable ? .resume : .pause, KeyboardShortcut("p", modifiers: [.command, .control])),
                item(folderCheck?.stop ?? .stopRescan, KeyboardShortcut(".", modifiers: .command)),
                item(.abandon, KeyboardShortcut(.delete, modifiers: [.command, .shift])),
            ],
            [
                item(.start(.checkForChanges), KeyboardShortcut("r", modifiers: [.command, .option])),
                LibraryMenuItem(
                    title: selectionCheckAction?.folderTitle ?? "Check Folder for Changes",
                    control: selectionCheckAction.map { .start($0) }
                ),
                item(.retryFailed),
                item(volumeControl),
            ],
        ]
    }

    /// Whether the settings offer Back Up Now, and it isn't gray there. The Library menu
    /// has it all the time.
    var canBackUpCatalog: Bool {
        let hasPlace = catalogBackupStatus?.hasPlace ?? hadBackupPlaceAtLaunch
        // A backup of a damaged catalog fails.
        let isDamaged = catalogBackupStatus?.isCatalogDamaged == true
        return hasPlace && !isDamaged && !isBackingUpCatalog && hasLibrary
    }

    /// Back Up Now in the Library menu. Like the button in the settings, it lets VoiceOver
    /// say the result.
    func backUpCatalogFromMenu() async {
        let (wasDamaged, before) = (isCatalogDamaged, catalogBackupProblems)
        guard let result = await backUpCatalogNow() else {
            return
        }
        guard !isWindowClosed else {
            // It would only say it once it is back.
            sayAboutBackups(result)
            return
        }
        let isMade = [CatalogBackupText.backedUp, CatalogBackupText.copiedToICloud].contains(result)
        if !isMade, !isCatalogDamaged {
            // They have the reason, and what helps. Otherwise the user would only see a number.
            showDetails()
        }
        // The window says a new problem itself (`AppShellView`), and that
        // has the reason for a failure too, though not always in the same words.
        // It leaves out what it said before.
        let problems = catalogBackupProblems
        let isSaidByTheWindow = isCatalogDamaged
            ? !wasDamaged : !problems.isEmpty && !problems.contains(where: before.contains)
        if isMade || !isSaidByTheWindow {
            say(result)
        }
    }

    /// The menu that a right-click in the folder tree opens. What can never apply to
    /// these folders isn't in it, and what is off for a moment says why.
    func folderMenu(for folderIDs: [Int64]) -> [OutlineMenuItem] {
        let labels = FolderLabelMenu(folders: folderList.known(folderIDs))
        var items = [
            OutlineMenuItem(
                title: labels.title,
                isEnabled: !labels.folderIDs.isEmpty,
                submenu: ColorLabelText.choices.map { label in
                    OutlineMenuItem(
                        title: labelText.labelText(for: label),
                        isEnabled: true,
                        isChecked: labels.isChecked(label),
                        image: label?.swatch(called: labelText.labelText(for: label))
                    ) { [weak self] in
                        // At once, so that quitting right after it waits for it.
                        Task.immediate { await self?.setFolderLabel(label, for: labels.folderIDs) }
                    }
                }
            ),
        ]
        if let action = folderList.checkAction(for: folderIDs) {
            let canStart = canPerform(.start(action))
            items.insert(
                OutlineMenuItem(
                    title: action.folderTitle, isEnabled: canStart,
                    help: canStart ? whenFolderCheckStarts : whyFolderCheckIsOff ?? whyIndexingIsOff
                ) { [weak self] in
                    self?.perform(.start(action))
                },
                at: 0
            )
        }
        // Indexing the same again is only in the Library menu.
        if let action = folderList.indexAction(for: folderIDs), action.indexesWhatIsLeft {
            let canStart = canPerform(.start(action))
            items.insert(
                OutlineMenuItem(
                    title: action.folderTitle, isEnabled: canStart, help: canStart ? nil : whyIndexingIsOff
                ) { [weak self] in
                    self?.perform(.start(action))
                },
                at: 0
            )
        }
        if let folder = folderToReveal(among: folderIDs) {
            items.append(OutlineMenuItem(
                title: "Reveal in Finder", isEnabled: whyMediaActionIsOff == nil, help: whyMediaActionIsOff
            ) { [weak self] in
                Task { await self?.revealFolder(folder.id) }
            })
        }
        let folder = folderForCollection(among: folderIDs)
        items.append(OutlineMenuItem(
            title: CollectionText.newForFolder, isEnabled: folder != nil && canEditCollections,
            help: whyNoCollection(for: folderIDs)
        ) { [weak self] in
            if let folder {
                Task.immediate { await self?.newSmartCollection(for: folder) }
            }
        })
        return items
    }

    /// Why chosen folders can't be checked now, or nil if they can. Only one such check goes on at a
    /// time, as there is only one of all folders.
    private var whyFolderCheckIsOff: String? {
        if currentSnapshot?.volumeStatus?.availability == .unavailable {
            return IndexingActionError.volumeUnavailable.userMessage
        }
        if case .folders(let name) = folderCheck {
            return "chidori is already checking \(name) for changes. Try again when it's done."
        }
        return !libraryWork.allows(.checkChosenFolders) || currentSnapshot?.rootFolder == nil
            ? IndexingActionError.busy.userMessage : nil
    }

    /// An index job isn't interrupted, and it can take hours.
    private var whenFolderCheckStarts: String? {
        isIndexing ? "This comes next, once indexing is done or paused." : nil
    }

    /// Why no folder can be indexed now.
    private var whyIndexingIsOff: String {
        if currentSnapshot?.volumeStatus?.availability == .unavailable {
            return IndexingActionError.volumeUnavailable.userMessage
        }
        if currentSnapshot?.coverage?.hasUserJob == true, !isIndexing {
            return "Indexing is paused. First choose Resume Indexing or Abandon Indexing in the Library menu."
        }
        return IndexingActionError.busy.userMessage
    }

    /// The color label of the folders selected in the tree, for the Library menu.
    var selectionLabelMenu: FolderLabelMenu {
        FolderLabelMenu(folders: folderList.known(selectedFolderIDs))
    }
}

extension CatalogBackupStatus {
    /// Whether there is somewhere to back up: a folder on the NAS or iCloud Drive that is
    /// switched on.
    var hasPlace: Bool { isFolderOn || iCloud.isOn }

    /// Whether there can be backups, also in a place that is switched off now.
    var mayHaveBackups: Bool { folder != nil || iCloud.isOn || newestBackup != nil }

    /// When chidori made the newest backup, in either place, also if that is off now.
    var newestBackup: Date? { [lastBackup, iCloud.lastCopy].compactMap(\.self).max() }
}

/// A menu that sets the color label of one or several folders.
struct FolderLabelMenu: Equatable {
    let folderIDs: [Int64]
    /// The different labels that the folders have now. Nil stands for no label.
    private let labels: Set<ChidoriDomain.Label?>

    init(folders: [Folder]) {
        folderIDs = folders.map(\.id)
        labels = Set(folders.map(\.colorLabel))
    }

    /// The title in the context menu of the folders.
    var title: String {
        folderIDs.count > 1 ? "Color Label for \(folderIDs.count) Folders" : "Color Label"
    }

    /// The title in the Library menu, where nothing else says that it is about folders.
    var menuBarTitle: String {
        folderIDs.count > 1 ? title : "Folder Color Label"
    }

    /// Whether all the folders have this label.
    func isChecked(_ label: ChidoriDomain.Label?) -> Bool {
        labels == [label]
    }
}

extension LibraryStatusControl {
    /// Whether it asks something in the window, or is about what is selected there.
    var needsWindow: Bool {
        switch self {
        case .pause, .resume, .stopRescan, .stopFolderCheck, .stopReading, .checkVolume, .connect, .retryFailed,
             .start(.checkForChanges): false
        case .abandon, .start: true
        }
    }

    var title: String {
        switch self {
        case .pause: return "Pause Indexing"
        case .resume: return "Resume Indexing"
        case .stopRescan, .stopFolderCheck: return "Stop Checking"
        case .stopReading: return "Stop Reading Photos"
        case .abandon: return "Abandon Indexing…"
        case .checkVolume: return "Check Volume Again"
        case .connect: return "Connect"
        case .retryFailed: return "Try Failed Folders Again"
        case .start(let action): return action.title
        }
    }

    /// The tooltip of its button, where the title doesn't say enough. The
    /// shortcuts belong to the Library menu (`AppModel.libraryMenu`).
    var help: String? {
        switch self {
        case .abandon: return "Stop for good and keep what is already indexed (⇧⌘⌫)"
        case .retryFailed: return "Try to index these folders again"
        case .stopRescan: return "Stop checking folders and photos (⌘.)"
        case .stopFolderCheck: return "Stop checking what you chose (⌘.)"
        case .stopReading: return "Stop reading photos until folders are checked again (⌘.)"
        case .pause, .resume, .checkVolume, .connect, .start: return nil
        }
    }

    var accessibilityHint: String {
        switch self {
        case .pause:
            return "Stops indexing so that you can resume it later."
        case .resume:
            return "Continues the queued or paused index job without changing its scope."
        case .stopReading:
            return "Stops reading photos until folders are checked again. Fingerprints already saved stay."
        case .stopRescan:
            return "Stops checking folders and photos. Folders stay as they are and fingerprints already saved stay."
        case .stopFolderCheck:
            return "Stops checking what you chose. Folders stay as they are and fingerprints already saved stay."
        case .abandon:
            return "Removes the queued or paused index job so that you can index other folders. What is already indexed stays."
        case .checkVolume:
            return "Reloads whether the root volume is mounted."
        case .connect:
            return "Lets macOS connect the share that the library is on."
        case .retryFailed:
            return "Indexes the folders that couldn't be read, and their subfolders."
        case .start(let action):
            return action.accessibilityHint
        }
    }
}
