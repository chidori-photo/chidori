import Foundation
import ChidoriDomain
import ChidoriServices

/// A check of one folder, nearly always of the open one.
struct OpenedFolderCheck {
    let folderID: Int64
    /// Whether it starts by itself, and not because the user opened the folder.
    let isAutomatic: Bool
    /// Whether it is because a picture showed another file than the catalog knows. The folder can be any
    /// whose photos are in view.
    var isForPicture = false
}

/// Folder rescans for external changes.
extension AppModel {
    /// Checks every indexed folder for changes, after looking for missing folders
    /// that came back (`CatalogIndexer.rescanScheduledFolders`).
    ///
    /// It hashes files and follows renames, off the main actor. The browser then
    /// shows what it found, without reopening the folder. After that, new folders
    /// inside chosen ones are indexed, without waiting for it. A queued or paused
    /// index job doesn't keep folders from being checked, only a running one.
    ///
    /// Returns once the check has ended, however often it had to make way
    /// (`ChangeChecks`). Returns false if it couldn't start or lost the volume.
    @discardableResult
    func rescanIndexedFolders() async -> Bool {
        guard libraryWork.allows(.checkAllFolders), hasVolumeToCheck, let changeChecks else {
            return false
        }
        // The tooltip of a thumbnail says that this tries the photo again. Not for each thing that
        // the check finds: it makes way for the photo, and would find the next one right after that.
        loadLoupePhotoAgain()
        // The folder that the user sees comes first.
        let openFolder = selectedFolderID.map { FirstFolder(id: $0, includesSubfolders: showsSubfolders) }
        switch await changeChecks.runForUser(beginningWith: openFolder) {
        case nil, .lostVolume: return false
        case .gotThrough, .stopped, .failed: return true
        }
    }

    /// Checks these folders and everything inside them, before every other check.
    ///
    /// Unlike a check of all folders, it can be started while something else goes on. Then it comes
    /// right after that. Its result is a message, because the user waits for it.
    func checkFolders(_ folderIDs: [Int64]) async {
        guard hasVolumeToCheck, let changeChecks else {
            return
        }
        _ = await changeChecks.runForUser(inFolders: folderIDs)
    }

    /// Has everything read that chidori needs to recognize the photos of this folder after a move. It goes
    /// on without the window, and a second folder comes next.
    func readyMove(of folderID: Int64, with others: Set<Int64>) async {
        guard hasVolumeToCheck, let changeChecks else {
            return
        }
        await changeChecks.readyMove(ofFolder: folderID, with: others)
    }

    /// Runs the checks that start by themselves, until its task is canceled.
    func runDueChecks() async {
        guard scheduledRescansEnabled else { return }
        await ChangeChecks.runWhenDue(
            { await self.changeChecks }, if: { await self.findsVolumeToCheck() }, pause: pauseBeforeDueCheck)
    }

    private func findsVolumeToCheck() async -> Bool {
        if let environment, currentSnapshot?.volumeStatus?.availability == .unavailable {
            // It may be back without a report of macOS.
            await loadLibrary(using: environment)
        }
        // While the NAS doesn't answer, a check would only wait for its time limits. It stays due.
        return hasVolumeToCheck && shownVolume != .noAnswer
    }

    /// Whether the window shows a library whose volume isn't away.
    var hasVolumeToCheck: Bool {
        currentSnapshot?.rootFolder != nil && currentSnapshot?.volumeStatus?.availability != .unavailable
    }

    /// Shows what a check says about itself. One that starts by itself doesn't repeat a
    /// message about an outage.
    ///
    /// The check waits for this, so nothing here may wait for the check, or for work that
    /// it makes way for.
    func showCheck(_ event: ChangeChecks.Event) async {
        guard let environment, let changeChecks else {
            return
        }
        let status = changeChecks.status
        // Setting it updates the window, also to the same value.
        let folders = changeChecks.folderIDs.map { nameFolders($0) }
        if shownCheck.folders != folders {
            shownCheck.folders = folders
        }
        if libraryWork.check != status {
            libraryWork.updateCheck(status)
        }
        switch event {
        case .started(let isAutomatic, let looksForChanges):
            shownCheck.isAutomatic = isAutomatic
            shownCheck.isLookingForChanges = looksForChanges
            if !isAutomatic {
                hasDismissedOutage = false
                shownCheck.dismissResult()
            }
            // Only reading photos says nothing about what a check couldn't do before.
            if looksForChanges { forgetRescanError(beforeAutomaticCheck: isAutomatic) }
        case .startedFolders(let isAutomatic):
            if !isAutomatic {
                hasDismissedOutage = false
            }
            shownCheck.dismissResult()
            forgetRescanError(beforeAutomaticCheck: isAutomatic)
        case .statusChanged:
            break
        case .found(let changes):
            await showChanges(changes, using: environment)
        case .ended(.gotThrough):
            forgetOutage()
        case .checkedFolders(let report):
            shownCheck.show(
                report,
                // A missing folder without photos is gone from the list by now.
                of: nameFolders(report.folderIDs, or: report.missingFolders),
                unreadable: nameFolders(report.unreadableFolderIDs)
            )
            if let result = shownCheck.result {
                say(result.kind.spoken(result.text))
            }
        case .over(.gotThrough), .over(.failed):
            await indexNewChosenFolders(using: environment)
        case .ended(.stopped), .over(.stopped), .over(.lostVolume):
            break // After an outage, indexing would fail too.
        case .ended(.lostVolume(let error)):
            await loadLibrary(using: environment, refreshing: .everything)
            showOutage(mapRescanError(error))
        case .ended(.failed(let error)):
            await loadLibrary(using: environment, refreshing: .everything)
            rescanError = mapRescanError(error)
        }
    }

    /// If folders are gone from the list and not among `others`, their number is still true.
    private func nameFolders(_ folderIDs: [Int64], or others: [Folder] = []) -> String {
        let folders = folderIDs.compactMap { id in
            folderList.known([id]).first ?? others.first { $0.id == id }
        }
        return folders.count == folderIDs.count
            ? ShownCheck.name(of: folders) : ShownCheck.count(folderIDs.count, "folder", "folders")
    }

    /// Removes the message of an earlier check. One that starts by itself leaves a message
    /// about an outage alone until it knows more.
    private func forgetRescanError(beforeAutomaticCheck isAutomatic: Bool) {
        if !isAutomatic || rescanError?.isVolumeAvailabilityError == false {
            rescanError = nil
        }
    }

    /// Shows that a check lost the volume, unless a message about this outage is still there,
    /// which would be announced again, or was dismissed. For checks that start by themselves,
    /// and for those that the user starts after `hasDismissedOutage` is reset.
    private func showOutage(_ error: RescanActionError) {
        if error == .volumeDisconnected {
            suspectNAS()
        }
        if !hasDismissedOutage, rescanError?.isVolumeAvailabilityError != true {
            rescanError = error
        }
    }

    /// Removes the message about a check at the user's request. Checks that start by
    /// themselves don't bring one about an outage back until one got through.
    func dismissRescanError() {
        hasDismissedOutage = rescanError?.isVolumeAvailabilityError == true
        rescanError = nil
    }

    /// The NAS was there long enough for a whole check or index job, so the message
    /// about an outage is no longer true, and the next outage is a new one.
    func forgetOutage() {
        hasDismissedOutage = false
        removeOutageMessage()
    }

    /// Removes a message about an outage, but a dismissed one stays dismissed. For when
    /// only a connection check has passed, which says nothing about whether the next check of
    /// folders gets through.
    func removeOutageMessage() {
        if rescanError?.isVolumeAvailabilityError == true {
            rescanError = nil
        }
    }

    /// Checks the folder shown at launch like one that the user opens.
    ///
    /// But if the volume isn't there, it waits for it: the rescan would only end with a message
    /// that the user didn't cause.
    func checkFolderShownAtLaunch(using environment: AppEnvironment) async {
        guard let folder = folderContents?.folder, canCheckWhenOpened(folder) else {
            return
        }
        // `currentSnapshot` can be from before a long wait for the first photos.
        guard (try? await environment.getVolumeStatus.execute())?.availability == .available else {
            noteUncheckedFolder(folder.id)
            return
        }
        await rescanFolderOnOpen(folder.id, using: environment)
    }

    /// Whether opening this folder checks it.
    ///
    /// One that an index job couldn't read is left to scheduled checks and Try Failed
    /// Folders Again. The window says why, and each opening would only fail again. While a job is
    /// paused, a stale folder may be waiting for it, and finding that out takes reading all
    /// folders.
    func canCheckWhenOpened(_ folder: Folder) -> Bool {
        folder.canBeRescanned && folder.failure == nil
            && (folder.indexState == .indexed || currentSnapshot?.coverage?.activeJob == nil)
    }

    /// Rescans one indexed folder after it is opened, without hashing, and
    /// refreshes only what the rescan changed.
    ///
    /// If another rescan is already running, the newest folder request is
    /// remembered and handled when that rescan finishes. Afterwards, new
    /// folders inside chosen ones are indexed, without waiting for that.
    ///
    /// If the NAS is away, the folder is checked once it is back (`recoverOnce`). That check
    /// is automatic, so it follows the same rule about messages as the scheduled ones.
    ///
    /// - Returns: Whether this folder was checked, or waits for the check that runs. If not,
    ///   no result of a check will replace the message about the one before.
    @discardableResult
    func rescanFolderOnOpen(
        _ folderID: Int64,
        isAutomatic: Bool = false,
        using environment: AppEnvironment
    ) async -> Bool {
        if currentSnapshot?.volumeStatus?.availability == .unavailable {
            noteUncheckedFolder(folderID)
        } else if !isAutomatic && shownVolume == .noAnswer {
            // It could only fail, and say again what the volume message says. `recoverOnce`
            // checks it once the NAS answers. Its own call is automatic and isn't held back:
            // a connection check has just passed, but after the launch the library can still
            // say that nobody knows whether the volume is mounted.
            noteUncheckedFolder(folderID)
            return false
        }
        guard canRescanOpenedFolder else {
            return false
        }
        var isWaiting = false
        let hasRescanned = await changeChecks?.during(.openedFolder) {
            // An index job may have started, or the user opened another folder.
            guard canRescanOpenedFolder, selectedFolderID == folderID else {
                return false
            }
            let check = OpenedFolderCheck(folderID: folderID, isAutomatic: isAutomatic)
            if isRescanning {
                // One that the user waits for has to answer.
                if !isAutomatic || waitingFolderChecks.opened == nil {
                    waitingFolderChecks.opened = check
                }
                isWaiting = waitingFolderChecks.opened?.folderID == folderID
                return false
            }
            await runOpenedFolderChecks(from: check, using: environment)
            return true
        }
        if hasRescanned == true {
            await goOnAfterOpenedFolders(using: environment)
        }
        return hasRescanned == true || isWaiting
    }

    /// Checks the folder of a photo soon, because its picture showed that something happened to the file.
    /// At most once a minute for each folder, and one after the other.
    ///
    /// Returns at once. If the folder can't be checked now, for example because an index job runs, the next
    /// such picture or refused change tries again.
    func checkFolderOfPhoto(_ folderID: Int64) {
        guard let environment, let folder = folderList.known([folderID]).first, canCheckWhenOpened(folder),
              waitingFolderChecks.addFolderOfPicture(folderID, at: environment.clock.nowMilliseconds()),
              // Otherwise the check that runs goes on with it.
              !isRescanning else {
            return
        }
        Task { [weak self] in
            await self?.checkFoldersOfPictures(using: environment)
        }
    }

    private func checkFoldersOfPictures(using environment: AppEnvironment) async {
        let hasRescanned = await changeChecks?.during(.openedFolder) {
            guard canRescanOpenedFolder, !isRescanning, let check = waitingFolderChecks.takeNext() else {
                return false
            }
            await runOpenedFolderChecks(from: check, using: environment)
            return true
        }
        if hasRescanned == true {
            await goOnAfterOpenedFolders(using: environment)
        }
    }

    /// Starts what the opened folders have left to do, once nothing keeps it from starting.
    private func goOnAfterOpenedFolders(using environment: AppEnvironment) async {
        let waitsForNewName = waitingFolderChecks.waitsForNewName
        waitingFolderChecks.waitsForNewName = false
        if waitsForNewName, scheduledRescansEnabled, let changeChecks {
            // An index job would go first. New folders are indexed once this is over.
            await changeChecks.compareRenamedFolders()
        } else {
            await indexNewChosenFolders(using: environment)
        }
    }

    /// Rescans the folder, then the newest one that was opened meanwhile, and those of pictures.
    private func runOpenedFolderChecks(
        from firstCheck: OpenedFolderCheck,
        using environment: AppEnvironment
    ) async {
        guard libraryWork.begin(.rescanningFolder) else {
            return
        }
        var nextCheck: OpenedFolderCheck? = firstCheck
        while let check = nextCheck {
            nextCheck = nil
            waitingFolderChecks.begin(check, at: environment.clock.nowMilliseconds())
            shownCheck.rescannedFolderID = check.folderID
            // Not those that are seen from now on: the check may have passed their files.
            let otherFiles = seenPhotos.beginCheck(ofFolder: check.folderID)
            forgetRescanError(beforeAutomaticCheck: check.isAutomatic)
            var cancelled = false
            var mappedError: RescanActionError?
            var report: RescanReport?
            do {
                try Task.checkCancellation()
                report = try await environment.indexer.rescanFolder(
                    check.folderID,
                    policy: .folderOpen
                )
            } catch is CancellationError {
                cancelled = true
                waitingFolderChecks.opened = nil
            } catch let error as CatalogError {
                if case .indexStateConflict = error {
                    // The folder changed state while it was opening; refreshing
                    // shows its current state instead of reporting an error.
                } else {
                    mappedError = mapRescanError(error)
                }
            } catch {
                mappedError = mapRescanError(error)
            }
            if !check.isForPicture, mappedError?.isVolumeAvailabilityError == true {
                noteUncheckedFolder(check.folderID)
            }
            if let report {
                outage.folderTriedAgain = nil
                if report.waitsForNewName { waitingFolderChecks.waitsForNewName = true }
                await showChanges(in: report, using: environment)
                await decideAboutOtherFiles(otherFiles, using: environment)
            } else {
                // The rescan didn't finish, or ffprobe is missing. The folder may be stale now, and
                // some of its changes may already be in the catalog.
                await loadLibrary(using: environment, refreshing: .everything)
            }
            seenPhotos.endCheck()
            // Apply the error after the refresh so a volume-disconnect
            // error is not mistaken for already-recovered availability.
            if check.isAutomatic, let mappedError, mappedError.isVolumeAvailabilityError {
                showOutage(mappedError)
            } else if rescanError != mappedError {
                // Without an error, a message about the outage is no longer true.
                rescanError = mappedError
            }
            if cancelled {
                break
            }
            nextCheck = waitingFolderChecks.takeNext()
        }
        libraryWork.end(.rescanningFolder)
        shownCheck.rescannedFolderID = nil
    }

    /// What the window calls the folder that `isRescanning` is about. It needn't be the open one: the user
    /// may have left it since, or a picture in a smart collection or a subfolder showed another file.
    var rescannedFolderName: String {
        shownCheck.rescannedFolderID.flatMap { $0 == selectedFolderID ? nil : nameFolders([$0]) } ?? "the open folder"
    }

    private var canRescanOpenedFolder: Bool {
        hasVolumeToCheck && libraryWork.allows(.checkOpenedFolder)
    }

    /// Shows what a check of all folders found, and the coverage. Only the parts
    /// that changed are read again, because a check can end or make way often.
    private func showChanges(
        _ changes: FoundChanges,
        using environment: AppEnvironment
    ) async {
        // First, so that whatever shows the new details asks for the new pictures.
        changes.itemIDsWithNewPictures.forEach(thumbnails.remove)
        replacedItems.report(changes.replacedItems.filter { selection.contains($0.key) })
        findCollectionsLosingPhotos(changes.renamedFolders, using: environment)
        var refresh: BrowserRefresh = []
        if changes.hasFolderChanges {
            refresh.insert(.folderList)
        }
        let openFolderChanged = dependsOnOtherFolders
            ? changes.hasCatalogChanges
            : selectedFolderID.map(changes.itemFolderIDs.contains) ?? false
        if openFolderChanged {
            refresh.insert(.contents)
        } else {
            // The NAS was just reached, so thumbnails that failed may load now.
            clearUnavailableThumbnailStates()
            if changes.hasCatalogChanges {
                // The load below only notices what is about the open view.
                collections.counts.photosChanged()
            }
        }
        await loadLibrary(using: environment, refreshing: refresh)
    }

    /// Shows it whenever reading a photo that just got a label or keyword found another photo
    /// in its place than chidori knew (`CatalogIndexer.foundPhotos`).
    ///
    /// The task holds only the stream, which ends with the indexer. So neither this model nor
    /// the catalog stays in memory because of it.
    func showFoundPhotos() {
        foundPhotosTask?.cancel()
        foundPhotosTask = (environment?.indexer.foundPhotos).map { foundPhotos in
            Task { [weak self] in
                for await changes in foundPhotos {
                    guard let self, let environment = self.environment else { return }
                    await self.showChanges(changes, using: environment)
                }
            }
        }
    }

    /// Refreshes the parts of the browser that a finished folder-open rescan
    /// changed. Reading the folder list and reloading the grid are slow in a
    /// large library, so an unchanged folder does neither.
    private func showChanges(
        in report: RescanReport,
        using environment: AppEnvironment
    ) async {
        var refresh: BrowserRefresh = []
        if report.subfoldersChanged || report.becameIndexed {
            refresh.insert(.folderList)
        }
        // A folder the user has since left is read again when it is reopened.
        // The view may also include it as a subfolder. Comparing is cheap, so it
        // doesn't matter if it is another folder's.
        if report.itemsChanged, selectedFolderID == report.folderID || dependsOnOtherFolders {
            refresh.insert(.contents)
        }
        if !refresh.contains(.contents), folderContents?.source == .folder(report.folderID) {
            // The rescan just reached the folder, so thumbnails that failed
            // earlier may load now. Reloading the contents does this as well.
            clearUnavailableThumbnailStates()
        }
        if report.itemsChanged, !refresh.contains(.contents) {
            // The user has left the folder since, but smart collections have its photos too.
            collections.counts.photosChanged()
        }
        guard !refresh.isEmpty else {
            // The same goes for its number in the tree.
            if report.itemsChanged {
                updatePhotoCounts()
            }
            return
        }
        await loadLibrary(using: environment, refreshing: refresh)
    }

    private func mapRescanError(_ error: Error) -> RescanActionError {
        switch mapIndexingError(error) {
        case .volumeUnavailable:
            return .volumeUnavailable
        case .volumeDisconnected:
            return .volumeDisconnected
        case .decoderUnavailable:
            return .decoderUnavailable
        default:
            return .failed
        }
    }
}
