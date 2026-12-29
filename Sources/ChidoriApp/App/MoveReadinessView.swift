import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What the details say about moving or renaming the open folder outside chidori.
enum MoveReadinessText {
    /// The answer, and below it what else is in the way or doesn't move along. Empty if nothing in the
    /// folder is labeled.
    ///
    /// - Parameter now: For the words of the last days.
    static func lines(_ readiness: MoveReadiness, isRoot: Bool, now: Date) -> [String] {
        []
    }

    /// The button that helps, or nil if none does.
    static func buttonTitle(_ readiness: MoveReadiness) -> String? {
        nil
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
                Text("Mount the volume first")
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
