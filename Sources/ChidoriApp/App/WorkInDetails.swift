import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What the work on the NAS said about itself at one moment. The details ask for it once a second
/// while they are open, and nobody does while they are closed.
struct WorkMoment: Equatable {
    var index: IndexProgress?
    var check: CheckProgress?
    var wait: NASWait?
}

/// The two lines below what goes on: how far it is, and where.
struct WorkLines: Equatable {
    enum Place: Equatable {
        /// A folder, and the names of those it is in, without the root folder.
        case folder(String, inside: [String])
        case note(String)
    }

    /// Nil as long as nobody knows it. The line keeps its place then, and so does the next.
    var amount: String?
    var place: Place?

    /// - Parameter root: The path of the root folder.
    init(indexing progress: IndexProgress?, wait: NASWait?, root: RelativePath?) {
        amount = progress.map { progress in
            "\(Self.folders(progress.finishedFolderCount, of: progress.foundFolderCount)) · "
                + "\(LibrarySummaryText.mediaText(progress.mediaCount)) so far"
        }
        place = Self.note(wait) ?? progress?.readingFolder.map { Self.place(of: $0, root: root) }
    }

    /// - Parameters:
    ///   - isRunning: Whether it reads now and didn't make way for something else.
    ///   - isFolderOpening: Whether a folder that the user opened is checked instead.
    init(
        checking progress: CheckProgress?, isRunning: Bool, isFolderOpening: Bool, wait: NASWait?, root: RelativePath?
    ) {
        switch progress?.amount {
        case .folderTimes(_, found: 0), .folders(_, found: 0), .photos(labeled: 0, others: 0), nil:
            break
        case .folderTimes(let asked, let found):
            amount = Self.folders(asked, of: found)
            // Without any changed folder, moved photos are what is left.
            place = .note(asked == found ? "Looking for moved photos" : "Looking for changed folders")
        case .folders(let finished, let found):
            amount = Self.folders(finished, of: found)
            // Only this is left to do then, and it can take a while.
            if finished == found { place = .note("Looking for moved photos") }
        case .photos(let labeled, others: 0):
            amount = "\(Self.count(labeled, "labeled photo")) read"
        case .photos(labeled: 0, let others):
            amount = "\(Self.count(others, "photo")) read"
        case .photos(let labeled, let others):
            amount = "\(Self.count(labeled, "labeled photo")) and \(Self.count(others, "other")) read"
        }
        if let folder = progress?.readingFolder {
            place = Self.place(of: folder, root: root)
        }
        if !isRunning {
            place = .note(isFolderOpening ? "Waiting until the open folder is checked" : "Goes on in a moment")
        } else if let note = Self.note(wait) {
            place = note
        }
    }

    private static func folders(_ finished: Int, of found: Int) -> String {
        "\(finished.formatted()) of \(LibrarySummaryText.foldersText(found))"
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }

    private static func note(_ wait: NASWait?) -> Place? {
        switch wait {
        case .thumbnails: .note("Waiting for thumbnails")
        case .answer: .note("Waiting for the NAS")
        case nil: nil
        }
    }

    private static func place(of folder: RelativePath, root: RelativePath?) -> Place {
        var names = RelativePath.components(of: folder.displayPath)
        if let root, folder.isInside(root) {
            names.removeFirst(RelativePath.components(of: root.displayPath).count)
        } else {
            // The root folder itself. What it is in says nothing about the library.
            names = names.suffix(1)
        }
        return .folder(names.last ?? folder.displayPath, inside: names.dropLast())
    }
}

extension AppModel {
    /// What the work on the NAS says now. It never waits, whatever the indexer is doing.
    var workMoment: WorkMoment {
        let indexer = environment?.indexer
        return WorkMoment(
            index: indexer?.progress ?? indexProgress, check: indexer?.checkProgress, wait: indexer?.wait)
    }

    /// The lines about the index job, or else about the check that goes on.
    func workLines(_ moment: WorkMoment) -> WorkLines {
        let root = currentSnapshot?.rootFolder?.path
        return isIndexing
            ? WorkLines(indexing: moment.index, wait: moment.wait, root: root)
            : WorkLines(
                checking: moment.check, isRunning: isScheduledRescanning, isFolderOpening: isRescanning,
                wait: moment.wait, root: root)
    }
}

/// How far the index job or the check is, and in which folder. Both lines have their place from the
/// beginning, so that nothing below them jumps.
struct WorkLinesView: View {
    let model: AppModel
    /// Here and not in the model, because only this view needs it, and only while it is there.
    @State private var moment: WorkMoment
    private let isFollowing: Bool

    /// - Parameter moment: For previews, whose work isn't real.
    init(model: AppModel, moment: WorkMoment? = nil) {
        self.model = model
        isFollowing = moment == nil
        // SwiftUI uses this only for a new view. So the lines are there at once.
        _moment = State(initialValue: moment ?? model.workMoment)
    }

    var body: some View {
        let lines = model.workLines(moment)
        VStack(alignment: .leading, spacing: 4) {
            Text(lines.amount ?? " ")
            WorkPlaceView(place: lines.place)
        }
        // Ends with the view, and so when the details are closed.
        .task {
            while isFollowing, (try? await Task.sleep(for: .seconds(1))) != nil {
                moment = model.workMoment
            }
        }
    }
}

/// One line with the folder and its path. If that is too long, it loses its middle, but not the name
/// of the folder.
private struct WorkPlaceView: View {
    let place: WorkLines.Place?

    var body: some View {
        HStack(spacing: 0) {
            switch place {
            case .folder(let name, let parents):
                Text("Now in: ")
                    .fixedSize()
                if !parents.isEmpty {
                    Text(parents.map { "\($0) › " }.joined())
                        .truncationMode(.middle)
                }
                Text(name)
                    .truncationMode(.middle)
                    // Gets its room before the others.
                    .layoutPriority(1)
            case .note(let text):
                Text(text)
            case nil:
                Text(" ")
            }
        }
        .lineLimit(1)
        // Japanese letters are taller, and folders come and go.
        .frame(height: 18)
        .help(tooltip)
    }

    private var tooltip: String {
        if case .folder(let name, let parents) = place { (parents + [name]).joined(separator: " › ") } else { "" }
    }
}
