import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What the details say about moving or renaming the open folder outside chidori.
enum MoveReadinessText {
    /// The answer, and below it what else is in the way or doesn't move along. Without labeled photos,
    /// there is only the latter, or nothing.
    ///
    /// - Parameter now: For the words of the last days.
    static func lines(_ readiness: MoveReadiness, isRoot: Bool, now: Date) -> [String] {
        let target = isRoot ? "its folders" : "it"
        let labels = labelLines(readiness, of: target)
        let collections = collectionLine(readiness)
        guard readiness.photoCount > 0 else {
            if !labels.isEmpty { return labels + collections.map(capitalized) }
            return collections.map { "If you move or rename \(target), \($0)" }
        }
        guard !readiness.isSafe else {
            return [safeText(readiness, isRoot: isRoot)] + labels + collections.map(capitalized)
                + checkedLines(readiness, now: now)
        }
        let obstacles = obstacles(readiness)
        let answer = "Don't move or rename \(target)\(readiness.isImpossible ? "" : " yet")"
        return ["\(answer): \(obstacles[0])"] + obstacles.dropFirst().map(capitalized)
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    private static func safeText(_ readiness: MoveReadiness, isRoot: Bool) -> String {
        // Outside the library, chidori finds nothing again.
        let place = readiness.isLibraryIndexed ? "within the library" : "within the indexed folders"
        let photos = readiness.photoCount == 1
            ? "the labeled photo" : "all \(readiness.photoCount.formatted()) labeled photos"
        return isRoot
            ? "Its folders are safe to move or rename \(place), with \(photos)"
            : "Safe to move or rename \(place): chidori recognizes \(photos) again"
    }

    /// With another name in the same place, chidori recognizes the folder itself, unless it has nothing to compare.
    private static func labelLines(_ readiness: MoveReadiness, of target: String) -> [String] {
        func line(_ change: String, _ count: Int) -> String? {
            guard count > 0 else { return nil }
            let labels = count == 1
                ? "the color label of 1 folder doesn't" : "the color labels of \(count.formatted()) folders don't"
            return "If you \(change), \(labels) move along"
        }
        return [
            line("move or rename \(target)", readiness.unrecognizedFolderCount),
            line("move \(target) to another folder",
                 readiness.labeledFolderCount - readiness.unrecognizedFolderCount),
        ].compactMap(\.self)
    }

    /// The smart collections that chidori knows for sure to stay as they are, in one line at most. There may be
    /// more, such as one with a rule about a folder above.
    private static func collectionLine(_ readiness: MoveReadiness) -> [String] {
        let names = readiness.collectionNames.map { "“\($0.text)”" }
        if names.count == 1 {
            return ["the smart collection \(names[0]) keeps its rule about the old place or name"]
        }
        guard !names.isEmpty else { return [] }
        // The first three, so that the text stays short.
        let shown = names.count > 3 ? names.prefix(3) + ["\((names.count - 3).formatted()) more"] : names
        return ["\(names.count.formatted()) smart collections keep their rules about the old place or name: "
            + shown.formatted(.list(type: .and))]
    }

    private static func checkedLines(_ readiness: MoveReadiness, now: Date) -> [String] {
        guard let time = readiness.lastCheckedAt else { return [] }
        let date = Date(timeIntervalSince1970: Double(time) / 1_000)
        let words = CatalogBackupText.relativeDate(date, now: now)
            ?? date.formatted(date: .abbreviated, time: .shortened)
        return ["Last read completely: \(words)"]
    }

    /// Only what lasts, because nothing else matters then, or else what can change.
    private static func obstacles(_ readiness: MoveReadiness) -> [String] {
        var texts: [String] = []
        var total: String? = " of \(readiness.photoCount.formatted())"
        /// Only the first number says of how many.
        func photos(_ count: Int, _ one: String, _ several: String) {
            guard count > 0 else { return }
            let isOne = readiness.photoCount == 1 || total == nil && count == 1
            texts.append("\(count.formatted())\(readiness.photoCount == 1 ? "" : total ?? "") "
                + "labeled \(isOne ? "photo" : "photos") \(count == 1 ? one : several)")
            total = nil
        }
        func photos(_ obstacle: MoveReadiness.PhotoObstacle, _ one: String, _ several: String) {
            photos(readiness.photos[obstacle] ?? 0, one, several)
        }
        func folders(_ obstacle: MoveReadiness.FolderObstacle, _ one: String, _ several: String) {
            guard let count = readiness.folders[obstacle] else { return }
            texts.append("\(count.formatted()) \(count == 1 ? one : several)")
        }
        photos(.copyInside, "has a copy in here, so chidori couldn't tell them apart",
               "have a copy in here, so chidori couldn't tell them apart")
        photos(.missingCopy, "has a copy that is missing, so chidori couldn't tell them apart",
               "have a copy that is missing, so chidori couldn't tell them apart")
        photos(.empty, "is an empty file", "are empty files")
        guard !readiness.isImpossible else { return texts }
        photos(.unread, "still has to be read", "still have to be read")
        for failure in PhotoReadFailure.allCases {
            let reason = switch failure {
            case .permissionDenied: "no permission"
            case .timedOut: "the NAS took too long"
            case .unreadable: "maybe damaged"
            }
            photos(.unreadable(failure), "couldn't be read: \(reason)", "couldn't be read: \(reason)")
        }
        photos(.possibleCopy, "may have a copy that still has to be read", "may have copies that still have to be read")
        photos(.unreadablePossibleCopy, "may have a copy that can't be read now", "may have copies that can't be read now")
        photos(.newCopy, "has a new copy that still has to be compared", "have new copies that still have to be compared")
        folders(.neverIndexed, "folder isn't completely indexed", "folders aren't completely indexed")
        folders(.indexing, "folder still has to be indexed", "folders still have to be indexed")
        folders(.unreadable, "folder couldn't be read", "folders couldn't be read")
        folders(.unchecked, "folder wasn't read completely for a day",
                "folders weren't read completely for a day")
        folders(.otherUnchecked, "other folder wasn't checked for two days, so a copy could be there",
                "other folders weren't checked for two days, so copies could be there")
        folders(.otherUnreadable, "other folder couldn't be read, so a copy could be there",
                "other folders couldn't be read, so copies could be there")
        folders(.otherIndexing, "other folder still has to be indexed, so a copy could be there",
                "other folders still have to be indexed, so copies could be there")
        folders(.twoSpellings, "name exists in two spellings", "names exist in two spellings")
        return texts
    }

    /// The button that helps, or nil if none does.
    static func buttonTitle(_ readiness: MoveReadiness) -> String? {
        guard readiness.photoCount > 0, readiness.canImprove else { return nil }
        if readiness.photos[.unread] != nil || readiness.photos[.possibleCopy] != nil { return "Read Them Now" }
        if readiness.photos.isEmpty, readiness.folders.keys.allSatisfy({ $0 == .unreadable }) { return "Try Again" }
        let hasFailed = readiness.photos.keys.contains { if case .unreadable = $0 { true } else { false } }
        return hasFailed ? "Try Again" : "Check Now"
    }

    static let explanation =
        "Labeled are photos and videos with a color label, a rating or keywords, also in subfolders."
}

/// What is known about moving the open folder at one moment.
struct MoveMoment: Equatable {
    enum Turn: Equatable {
        /// Nobody asked for it.
        case none
        case running
        /// After another folder.
        case next
    }

    /// Nil as long as chidori is still counting.
    var readiness: MoveReadiness?
    var turn = Turn.none
    var hasFailed = false
    /// Whether counting takes so long that the user wonders.
    var isSlow = false
}

extension AppModel {
    /// Whether what the user asked for this folder goes on or comes next. It never waits.
    func moveTurn(of folderID: Int64) -> MoveMoment.Turn {
        switch changeChecks?.foldersReadiedForMove.firstIndex(of: folderID) {
        case nil: .none
        // One that waits for another check of chosen folders is the first one too.
        case 0 where changeChecks?.folderIDs == [folderID]: .running
        case _: .next
        }
    }
}

/// Whether the open folder can be moved outside chidori, and the button that makes it ready.
///
/// It counts only while the details are open, again and again, so the numbers go down while photos are
/// read.
struct MoveReadinessView: View {
    let model: AppModel
    let folder: Folder
    /// Here and not in the model, because only this view needs it, and only while it is there.
    @State private var moment: MoveMoment
    private let isFollowing: Bool

    /// - Parameter moment: For previews, whose photos aren't real.
    init(model: AppModel, folder: Folder, moment: MoveMoment? = nil) {
        self.model = model
        self.folder = folder
        isFollowing = moment == nil
        _moment = State(initialValue: moment ?? MoveMoment(turn: model.moveTurn(of: folder.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let readiness = moment.readiness {
                ForEach(MoveReadinessText.lines(readiness, isRoot: folder.isRoot, now: .now), id: \.self) { line in
                    Text(line)
                }
                .help(MoveReadinessText.explanation)
                if let title = MoveReadinessText.buttonTitle(readiness) {
                    button(title, readiness)
                }
            } else if moment.hasFailed {
                Text("chidori can't tell now whether it is safe to move")
            } else if !isFollowing || model.environment?.checkMoveReadiness != nil {
                // Keeps the place of the answer, which is usually there at once.
                Text(moment.isSlow ? "Finding out whether it is safe to move…" : " ")
            }
        }
        // These end with the view, and so when the details are closed.
        .task { await count() }
        .task {
            while isFollowing, (try? await Task.sleep(for: .seconds(1))) != nil {
                let turn = model.moveTurn(of: folder.id)
                if moment.turn != turn { moment.turn = turn }
                if moment.readiness == nil { moment.isSlow = true }
            }
        }
    }

    private func button(_ title: String, _ readiness: MoveReadiness) -> some View {
        let isAway = !model.hasVolumeToCheck
        return HStack(spacing: 8) {
            Button(title) {
                Task {
                    await model.readyMove(of: folder.id, with: readiness.otherFolderIDsToCheck)
                    moment.turn = model.moveTurn(of: folder.id)
                }
            }
            .disabled(isAway || moment.turn != .none)
            // Beside the button, so that nothing jumps when it comes or goes.
            if isAway {
                Text("Connect the volume first")
            } else if moment.turn == .next {
                Text("Comes next")
            } else if moment.turn == .running, model.isIndexing {
                Text("Starts after indexing")
            }
        }
        .padding(.vertical, 4)
    }

    private func count() async {
        guard isFollowing, let check = model.environment?.checkMoveReadiness else { return }
        let clock = ContinuousClock()
        while !Task.isCancelled {
            let start = clock.now
            let readiness = try? await check.execute(folderID: folder.id)
            guard !Task.isCancelled else { return }
            // An old answer could be wrong by now.
            let next = MoveMoment(
                readiness: readiness, turn: model.moveTurn(of: folder.id), hasFailed: readiness == nil)
            if moment != next { moment = next }
            // In a large folder, counting takes longer, and then it has longer breaks as well.
            try? await Task.sleep(for: max(.seconds(1), start.duration(to: clock.now) * 10))
        }
    }
}

#if DEBUG
/// Every kind of answer, with its button.
#Preview("Whether the open folder can be moved") {
    let model = PreviewFixtures.makeModel()
    VStack(alignment: .leading, spacing: 16) {
        if let folder = model.folderContents?.folder {
            ForEach(PreviewFixtures.moveMoments, id: \.name) { example in
                MoveReadinessView(model: model, folder: folder, moment: example.moment)
            }
        }
    }
    .font(.role(.explanation))
    .padding()
    .frame(width: 560)
}
#endif
