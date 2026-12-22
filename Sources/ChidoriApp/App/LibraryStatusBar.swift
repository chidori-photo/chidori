import SwiftUI
import ChidoriDomain
import ChidoriServices

/// A button of the status bar.
enum LibraryStatusControl: Hashable {
    case pause
    case resume
    case abandon
    case checkVolume
    case start(LibraryIndexAction)
}

/// What the status bar says and offers.
struct LibraryStatus: Equatable {
    let text: String
    let controls: [LibraryStatusControl]
    let more: [LibraryIndexAction]

    init(
        coverage: IndexCoverage,
        volume: VolumeAvailability,
        isIndexing: Bool,
        isRescanning: Bool
    ) {
        text = LibrarySummaryText.coverageText(coverage)
        controls = []
        more = [.chooseFolders]
    }
}

struct LibraryStatusBar: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    let error: AppModel.RootFolderActionError?

    var body: some View {
        LibrarySummaryPane(model: model, snapshot: snapshot, error: error)
    }
}
