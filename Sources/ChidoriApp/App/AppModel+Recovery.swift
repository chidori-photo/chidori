import ChidoriDomain
import ChidoriServices

/// What an outage kept from loading, and what is known about why.
struct OutageLosses {
    /// Thumbnails that failed since the last connection check began, so nobody knows yet
    /// whether it was the NAS or the photo. True if the error says nothing about the photo.
    var unexplained: [Int64: Bool] = [:]
    /// Whether the last connection check failed.
    var isAway = false
    /// Thumbnails that failed during an outage.
    var thumbnails: Set<Int64> = []
    /// Thumbnails that were given the benefit of the doubt. A photo that always takes too
    /// long would otherwise be asked for again without end.
    var triedAgain: Set<Int64> = []
    /// The folder that couldn't be checked when it was opened.
    var folderID: Int64?
    /// The folder that was checked again although the last connection check hadn't failed. If
    /// that ends in the same way, only the user can tell what is wrong.
    var folderTriedAgain: Int64?
    /// Whether that folder is being checked now.
    var isCheckingFolder = false
    /// The wait for the next connection check. Canceling it makes that one start now.
    var pause: Task<Void, Never>?

    var isEmpty: Bool { unexplained.isEmpty && thumbnails.isEmpty && folderID == nil }

    /// The thumbnails belong to the open folder, so another one starts anew.
    mutating func forgetThumbnails() {
        unexplained.removeAll()
        thumbnails.removeAll()
        triedAgain.removeAll()
    }
}

/// Loading by itself what an outage kept from loading.
///
/// The volume's status can't tell when: a NAS that stalls stays mounted, and one that is gone
/// only for a moment may be back before anyone looks. So whatever failed asks for a
/// connection check (decision 0016), which is repeated until one passes. There is never more
/// than one at a time, and none unless something failed.
extension AppModel {
    /// Remembers a thumbnail that failed, if the NAS can be the reason.
    func noteFailedThumbnail(_ itemID: Int64, _ error: any Error) {
        switch error {
        case ThumbnailServiceError.volumeUnavailable, NASReadError.timedOut, ImageDecodingError.timedOut:
            // The NAS may be back by the time of the check, so that can pass.
            outage.unexplained[itemID] = true
        case ImageDecodingError.unreadable:
            outage.unexplained[itemID] = false
        default:
            return
        }
        recover()
    }

    /// Remembers that the folder the user opened couldn't be checked, because the NAS was away.
    /// The newest one counts, because only the open folder is checked by itself.
    func noteUncheckedFolder(_ folderID: Int64) {
        outage.folderID = folderID
        recover()
    }

    /// Makes the next connection check start now.
    func noteVolumeIsBack() {
        outage.pause?.cancel()
    }

    /// Runs connection checks until nothing is left to make up for.
    ///
    /// The task holds the model only during a check, so that a closed library can go.
    private func recover() {
        guard recovery == nil else {
            return
        }
        recovery = Task { [weak self] in
            while await self?.recoverOnce() == true {
                let pause = self?.outage.pause
                await pause?.value
            }
        }
    }

    /// Runs one connection check, and lets everything load again if it passes.
    ///
    /// - Returns: Whether another one may be needed, after `outage.pause`.
    private func recoverOnce() async -> Bool {
        guard let environment, !outage.isEmpty else {
            recovery = nil
            outage.isAway = false
            return false
        }
        // What fails from now on needs the next check.
        var failed = outage.unexplained
        outage.unexplained = [:]
        outage.pause = nil
        let isConnected = await environment.indexer.isConnected()
        if isConnected, volumeAvailability == .unavailable {
            // It is back without a report of macOS.
            await lookAtVolume()
        }
        // While a refresh runs, the window can still show the volume as gone. Its end is news.
        guard isConnected, volumeAvailability != .unavailable else {
            outage.thumbnails.formUnion(failed.keys)
            outage.triedAgain.subtract(failed.keys)
            outage.isAway = true
            // macOS may not have reported it. Nothing waits for this, because it can take as
            // long as the NAS doesn't answer.
            Task { [weak self] in await self?.lookAtVolume() }
            outage.pause = Task { [pauseBetweenConnectionChecks] in try? await pauseBetweenConnectionChecks() }
            return true
        }
        if outage.isAway {
            // All that failed since the last check did so during the outage, or as it ended.
            outage.thumbnails.formUnion(failed.keys)
            outage.thumbnails.formUnion(outage.unexplained.keys)
            failed = [:]
            outage.unexplained = [:]
            outage.folderTriedAgain = nil
            outage.isAway = false
        }
        let doubtful = Set(failed.filter(\.value).keys)
        let again = outage.thumbnails.union(doubtful.subtracting(outage.triedAgain))
        outage.thumbnails = []
        outage.triedAgain.formUnion(doubtful)
        // Only a view that shows such a photo asks for it again, now or once it is scrolled there.
        for itemID in again where thumbnailStates[itemID] == .unavailable {
            thumbnailStates.removeValue(forKey: itemID)
        }
        // After the thumbnails, because the check can take a while.
        if let folderID = outage.folderID {
            outage.folderID = nil
            // Does nothing if the user has left it.
            if folderID != outage.folderTriedAgain {
                outage.folderTriedAgain = folderID
                outage.isCheckingFolder = true
                await rescanFolderOnOpen(folderID, isAutomatic: true, using: environment)
                outage.isCheckingFolder = false
            }
        }
        return true
    }
}
