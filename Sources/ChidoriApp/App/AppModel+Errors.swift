import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-facing action errors owned by `AppModel`.
extension AppModel {
    // What of a job, a check and a folder listing the window shows. The volume message
    // (`volumeMessage`) can say the same, and then it is the only one. What failed is kept: a
    // job still has to be resumed once the NAS answers.
    var shownIndexingError: IndexingActionError? {
        indexingError.flatMap {
            volumeMessageSays(aboutVolume: $0.isAboutVolume, asksToConnect: $0 == .volumeUnavailable) ? nil : $0
        }
    }

    var shownRescanError: RescanActionError? {
        rescanError.flatMap {
            volumeMessageSays(
                aboutVolume: $0.isVolumeAvailabilityError, asksToConnect: $0 == .volumeUnavailable
            ) ? nil : $0
        }
    }

    var shownFolderListingError: FolderListingError? {
        folderListingError.flatMap {
            volumeMessageSays(aboutVolume: $0.isAboutVolume, asksToConnect: false) ? nil : $0
        }
    }

    /// - Parameter aboutVolume: Whether the NAS not answering can be all that went wrong.
    /// - Parameter asksToConnect: Whether it only says what the Connect button beside the
    ///   message about an unmounted volume is for.
    private func volumeMessageSays(aboutVolume: Bool, asksToConnect: Bool) -> Bool {
        switch shownVolume {
        case .noAnswer: aboutVolume
        case .unavailable: asksToConnect
        case .available: false
        }
    }

    enum RootFolderActionError: Equatable, Sendable {
        case folderLocation(FolderLocationError)
        case rootAlreadyExists
        case failed

        var kind: MessageKind { self == .rootAlreadyExists ? .note : .problem }
        var spokenMessage: String { kind.spoken(userMessage) }

        var userMessage: String {
            switch self {
            case .folderLocation(.volumeRootSelected):
                return "Choose a folder inside the volume, not the volume itself."
            case .folderLocation(.volumeNotMounted):
                return "That volume isn't mounted. Mount it in Finder, then choose the folder again."
            case .folderLocation(.unsupportedVolume):
                return "This volume can't be used. Choose a folder on an SMB network share or a local Mac volume."
            case .folderLocation(.invalidFolderPath):
                return "That folder path can't be used. Choose the folder again."
            case .failed:
                return "Couldn't add that folder. Check that the folder is still available, disk space, and permissions, then choose it again."
            case .rootAlreadyExists:
                return "A root folder is already added. The existing folder was kept and is shown below."
            }
        }
    }

    enum IndexingActionError: Error, Equatable, Sendable {
        case folderLocation(FolderLocationError)
        case invalidSelection
        case notUnderRoot
        case folderMissing
        case volumeMismatch
        case volumeUnavailable
        case volumeDisconnected
        case tooManyFolderFailures
        case decoderUnavailable
        case interruptionFailed
        case jobAlreadyActive
        /// Something else started before the user's choice arrived.
        case busy
        case failed

        /// What the user wants is happening already, or only later if they ask again.
        var kind: MessageKind { self == .jobAlreadyActive ? .note : .problem }
        var spokenMessage: String { kind.spoken(userMessage) }

        /// The same once the volume is there again: then nothing is left to reconnect.
        func userMessage(volume: VolumeAvailability) -> String {
            if self == .volumeDisconnected, volume != .unavailable {
                return "The volume disconnected while indexing. Choose Resume Indexing."
            }
            return userMessage
        }

        var isAboutVolume: Bool { self == .volumeUnavailable || self == .volumeDisconnected }

        var userMessage: String {
            switch self {
            case .volumeUnavailable:
                return "The volume isn't mounted. Connect it, then try again."
            case .volumeDisconnected:
                return "The volume disconnected while indexing. Connect it again, then choose Resume Indexing."
            case .tooManyFolderFailures:
                return "Indexing paused because several folders in a row couldn't be read or took too long. Check in Finder that the volume works, then choose Resume Indexing. It goes on with the other folders."
            case .folderLocation(.volumeNotMounted):
                return "That volume isn't mounted. Mount it in Finder, then choose the folders again."
            case .folderLocation(.volumeRootSelected), .folderLocation(.invalidFolderPath), .invalidSelection:
                return "Choose folders inside the root folder, not the root folder or volume itself."
            case .notUnderRoot:
                return "That folder isn't inside the root folder. Choose folders inside it."
            case .folderMissing:
                return "That folder is marked as missing. Use Check for Changes to find it again, then choose it."
            case .volumeMismatch:
                return "That folder is on a different volume. Choose folders on the same volume as the root folder."
            case .folderLocation(.unsupportedVolume):
                return "This volume can't be used. Choose folders on the root folder's SMB share or local Mac volume."
            case .decoderUnavailable:
                return "Videos can't be read because ffprobe is missing. Install FFmpeg with Homebrew, then choose Resume Indexing."
            case .interruptionFailed:
                return "chidori couldn't pause indexing safely. Reopen chidori, then choose Resume Indexing."
            case .jobAlreadyActive:
                return "Indexing is already queued or running."
            case .busy:
                return "chidori is indexing or checking for changes. Try again when it's done."
            case .failed:
                return "Indexing stopped unexpectedly. Check that the folder is still available, disk space, and permissions, then choose Resume Indexing or start it again."
            }
        }
    }

    enum BrowserError: Error, Equatable, Sendable {
        case folderNotFound
        case loadFailed

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "That folder is no longer in the catalog. Choose another folder."
            case .loadFailed:
                return "Couldn't load this folder. Try again or reopen chidori."
            }
        }
    }

    enum RescanActionError: Error, Equatable, Sendable {
        case volumeUnavailable
        case volumeDisconnected
        case decoderUnavailable
        case failed

        var userMessage: String {
            switch self {
            case .volumeUnavailable:
                return "The volume isn't mounted. Connect it, then choose Check for Changes."
            case .volumeDisconnected:
                return "The volume disconnected during the check. Connect it again, then choose Check for Changes."
            case .decoderUnavailable:
                return "Some videos couldn't be read because ffprobe is missing. Install FFmpeg with Homebrew, then choose Check for Changes."
            case .failed:
                return "Couldn't check folders for changes. Check that the folder is still available, then choose Check for Changes."
            }
        }

        /// A volume that is mounted needs no connecting.
        func userMessage(volume: VolumeAvailability) -> String {
            if self == .volumeDisconnected, volume != .unavailable {
                return "The volume disconnected during the check. Choose Check for Changes."
            }
            return userMessage
        }

        var isVolumeAvailabilityError: Bool {
            switch self {
            case .volumeUnavailable, .volumeDisconnected:
                return true
            default:
                return false
            }
        }
    }
}
