import Foundation
import ChidoriDomain
import ChidoriServices

/// What an outage kept from loading, and what is known about why.
struct OutageLosses {
    /// A picture that couldn't be loaded, by the ID of its item.
    enum Picture: Hashable {
        case thumbnail(Int64)
        /// The large photo in Loupe view.
        case largePhoto(Int64)

        var thumbnailID: Int64? {
            if case .thumbnail(let itemID) = self { itemID } else { nil }
        }
    }

    /// Pictures that failed since the last connection check began, so nobody knows yet
    /// whether it was the NAS or the photo. True if the error says nothing about the photo.
    var unexplained: [Picture: Bool] = [:]
    /// Whether the last connection check failed.
    var isAway = false
    /// Whether an index job or a check said that the volume disconnected since the last
    /// connection check began. Only that check decides.
    var isSuspected = false
    /// How many outages have ended, so that a slow read can tell whether one did meanwhile.
    var endedCount = 0
    /// Pictures that failed during an outage.
    var pictures: Set<Picture> = []
    /// Pictures that were given the benefit of the doubt. A photo that always takes too
    /// long would otherwise be asked for again without end.
    var triedAgain: Set<Picture> = []
    /// Names the load of the photo in Loupe view that runs now. Nil if none does.
    var largePhotoLoad: UUID?
    /// The folder that couldn't be checked when it was opened.
    var folderID: Int64?
    /// The folder that was checked again although the last connection check hadn't failed. If
    /// that ends in the same way, only the user can tell what is wrong.
    var folderTriedAgain: Int64?
    /// Whether that folder is being checked now.
    var isCheckingFolder = false
    /// The wait for the next connection check.
    var pause: Task<Void, Never>?
    /// Set when what the pause or the running check waited for no longer holds: how long to
    /// wait instead. Zero means to check now.
    var sooner: Duration?

    var isEmpty: Bool { unexplained.isEmpty && pictures.isEmpty && folderID == nil }

    /// The pictures belong to the open folder, so another one starts anew.
    mutating func forgetPictures() {
        unexplained.removeAll()
        pictures.removeAll()
        triedAgain.removeAll()
    }
}

/// Loading by itself what an outage kept from loading, and noticing that the NAS doesn't answer.
///
/// The volume's status can't tell: a NAS that stalls stays mounted, and one that is gone only
/// for a moment may be back before anyone looks. So whatever failed asks for a connection
/// check (decision 0016), which is repeated until one passes, less and less often
/// (`ConnectionWatch`). There is none unless something failed.
extension AppModel {
    /// Whether nothing can be read from the NAS, as far as chidori knows: its volume isn't
    /// mounted, or doesn't answer. One can turn into the other at any time, so whoever only
    /// cares that nothing can be read asks this.
    private var isNASAway: Bool { shownVolume != .available }

    /// Remembers a thumbnail that failed, if the NAS can be the reason.
    func noteFailedThumbnail(_ itemID: Int64, _ error: any Error) {
        switch error {
        case ThumbnailServiceError.volumeUnavailable, NASReadError.timedOut, ImageDecodingError.timedOut:
            // The NAS may be back by the time of the check, so that can pass.
            outage.unexplained[.thumbnail(itemID)] = true
        case ImageDecodingError.unreadable:
            outage.unexplained[.thumbnail(itemID)] = false
        default:
            return
        }
        if isNASAway {
            thumbnails.noteAway([itemID])
        }
        recover()
    }

    /// Remembers that the photo in Loupe view failed, if the NAS can be the reason.
    ///
    /// - Parameter endedOutages: `OutageLosses.endedCount` from when it began to load.
    func noteFailedLargePhoto(_ itemID: Int64, _ error: LargePhotoError, endedOutages: Int) {
        switch error {
        case .disconnected, .tooSlow, .unreadable:
            // Unlike thumbnails, `LargePhotos` ran a connection check, so the last two are about the
            // photo. But one that hung during an outage can fail only after the NAS is back.
            outage.unexplained[.largePhoto(itemID)] = error == .disconnected || endedOutages != outage.endedCount
            recover()
            if error == .disconnected {
                // So that the window says so at once, also while the next connection check waits. Nothing
                // waits for this, because it can take as long as the NAS doesn't answer.
                Task { [weak self] in await self?.lookAtVolume() }
            }
        case .missing, .damaged, .unsupported, .tooLarge, .noMemory, .showThumbnail:
            break
        }
    }

    /// Remembers that the folder the user opened couldn't be checked, because the NAS was away.
    /// The newest one counts, because only the open folder is checked by itself.
    func noteUncheckedFolder(_ folderID: Int64) {
        outage.folderID = folderID
        recover()
    }

    /// Asks for a connection check, because something says that the NAS may not answer.
    func suspectNAS() {
        outage.isSuspected = true
        recover()
    }

    /// Makes the next connection check start now.
    func noteVolumeIsBack() {
        volume.watch.startOver()
        checkSooner(after: .zero)
        recover()
    }

    /// Ends the checks. macOS reports it when the volume is back.
    func noteVolumeIsGone() {
        // Unmounting proves nothing about a NAS that was in doubt. Perhaps only an index job
        // or a check noticed, so nothing else would ask for a check once the volume is back.
        outage.isSuspected = outage.isSuspected || volume.watch.isUnsettled
        volume.watch.unmounted()
        // Its return is news by itself, so there is nothing to compare the next mount with.
        volume.mount = nil
        checkSooner(after: .zero)
    }

    /// After sleep the next check comes soon, but not before the network had a moment.
    func noteWake() {
        volume.watch.startOver()
        if recovery != nil {
            checkSooner(after: volume.watch.nextWait())
        }
    }

    /// Does nothing while no check is planned or running.
    private func checkSooner(after wait: Duration) {
        guard recovery != nil else {
            return
        }
        outage.sooner = wait
        outage.pause?.cancel()
    }

    /// Runs connection checks until nothing is left to make up for, and the NAS isn't silent.
    ///
    /// The task holds the model only during a check, so that a closed library can go. As it
    /// waits for each check, there is never more than one at a time, also if one never ends.
    private func recover() {
        guard recovery == nil else {
            return
        }
        recovery = Task { [weak self] in
            var next = await self?.recoverOnce()
            while let wait = next {
                await self?.startPause(wait)?.value
                next = self?.takeSooner()
                if next == nil {
                    next = await self?.recoverOnce()
                }
            }
        }
    }

    /// The pause before the next check, or nil if that one is due now.
    private func startPause(_ wait: Duration) -> Task<Void, Never>? {
        guard wait > .zero, outage.sooner == nil else {
            return nil
        }
        outage.pause = Task { [pauseBetweenConnectionChecks] in try? await pauseBetweenConnectionChecks(wait) }
        return outage.pause
    }

    private func takeSooner() -> Duration? {
        defer { outage.sooner = nil }
        return outage.sooner
    }

    /// Runs one connection check, and lets everything load again if it passes.
    ///
    /// - Returns: How long to wait before another one, or nil if none is needed.
    private func recoverOnce() async -> Duration? {
        guard let environment, !outage.isEmpty || outage.isSuspected || volume.watch.isUnsettled else {
            recovery = nil
            outage.isAway = false
            return nil
        }
        if volume.availability == .unavailable {
            // No check can pass, and macOS reports when the volume is back.
            keepFailedPictures(outage.unexplained)
            outage.unexplained = [:]
            volume.watch.unmounted()
            recovery = nil
            return nil
        }
        // What fails from now on needs the next check.
        let failed = outage.unexplained
        let isSuspected = outage.isSuspected
        outage.unexplained = [:]
        outage.isSuspected = false
        outage.pause = nil
        outage.sooner = nil
        let answer = await environment.indexer.checkNAS()
        // Nothing is learned from a check that the volume went away during, and a "no" may
        // only mean that the Mac slept or the volume was mounted meanwhile.
        let isOutdated = volume.availability == .unavailable || (answer != .answers && outage.sooner != nil)
        if isOutdated {
            // But something was wrong, so what failed isn't blamed on the photos.
            keepFailedPictures(failed)
            outage.isSuspected = outage.isSuspected || isSuspected
            return takeSooner() ?? .zero
        }
        outage.sooner = nil
        switch answer {
        case .answers:
            volume.watch.answered(at: environment.clock.awakeTime())
            await nasAnswersAgain(failed, using: environment)
            return .zero
        case .silent, .notMounted:
            // An unmounted volume couldn't answer the doubt, so it stays.
            outage.isSuspected = outage.isSuspected || (answer == .notMounted && isSuspected)
            let wait = answer == .silent
                ? volume.watch.failed(at: environment.clock.awakeTime()) : volume.watch.nextWait()
            keepFailedPictures(failed)
            // macOS may not have reported it. Nothing waits for this, because it can take as
            // long as the NAS doesn't answer.
            Task { [weak self] in await self?.lookAtVolume() }
            return wait
        }
    }

    /// Keeps the pictures that failed for a check that passes, and says about their thumbnails
    /// that the NAS is away rather than that they took too long.
    private func keepFailedPictures(_ failed: [OutageLosses.Picture: Bool]) {
        outage.pictures.formUnion(failed.keys)
        outage.triedAgain.subtract(failed.keys)
        outage.isAway = true
        if isNASAway {
            // Also those that failed while the check ran.
            thumbnails.noteAway(outage.pictures.union(outage.unexplained.keys).compactMap(\.thumbnailID))
        }
    }

    /// Removes what a folder listing or opening a photo said if the outage that just ended
    /// can be all it was about. What a job said stays, because it still has to be resumed.
    private func forgetMessagesOfOutage() {
        if folderListingError?.isAboutVolume == true {
            folderListingError = nil
        }
        if mediaActionError?.isAboutVolume == true {
            mediaActionError = nil
        }
    }

    /// Lets everything load again that couldn't, after a connection check has passed.
    private func nasAnswersAgain(
        _ failedSinceCheck: [OutageLosses.Picture: Bool], using environment: AppEnvironment
    ) async {
        var failed = failedSinceCheck
        let hasEndedOutage = outage.isAway
        if hasEndedOutage {
            // All that failed since the last check did so during the outage, or as it ended.
            outage.pictures.formUnion(failed.keys)
            outage.pictures.formUnion(outage.unexplained.keys)
            failed = [:]
            outage.unexplained = [:]
            outage.folderTriedAgain = nil
            outage.isAway = false
            outage.endedCount += 1
            forgetMessagesOfOutage()
        }
        let doubtful = Set(failed.filter(\.value).keys)
        let again = outage.pictures.union(doubtful.subtracting(outage.triedAgain))
        outage.pictures = []
        outage.triedAgain.formUnion(doubtful)
        // Only a view that shows such a photo asks for it again, now or once it is scrolled there.
        for picture in again {
            switch picture {
            case .thumbnail(let itemID):
                thumbnails.forgetFailure(of: itemID)
            case .largePhoto(let itemID):
                // One that is being loaded again already says itself if that fails.
                if itemID == selectedItemID, outage.largePhotoLoad == nil {
                    // The file is large, so chidori asks for it by itself only once for each
                    // outage. A volume message that comes or goes reads it again as well,
                    // because it gives the photo another size.
                    outage.triedAgain.insert(picture)
                    loadLoupePhotoAgain()
                }
            }
        }
        // After the pictures, because the check can take a while.
        var isCheckedAgain = false
        if let folderID = outage.folderID {
            outage.folderID = nil
            // Does nothing if the user has left it.
            if folderID != outage.folderTriedAgain {
                outage.folderTriedAgain = folderID
                outage.isCheckingFolder = true
                isCheckedAgain = await rescanFolderOnOpen(folderID, isAutomatic: true, using: environment)
                outage.isCheckingFolder = false
            }
        }
        // A check of the folder says itself how it ends, and without the message meanwhile, one
        // that fails too would bring it right back. If there is none, because something else
        // goes on or the folder was left, the message from before the outage would stay.
        if hasEndedOutage, !isCheckedAgain {
            removeOutageMessage()
        }
    }
}
