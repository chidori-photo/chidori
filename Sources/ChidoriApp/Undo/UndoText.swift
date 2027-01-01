import ChidoriDomain

enum UndoDirection {
    case undo, redo
}

/// What Edit > Undo and Redo show.
struct UndoMenu: Equatable {
    /// What the item would take back, or nil if there is nothing. Empty while that isn't
    /// known yet, because a change is running.
    let undo: String?
    let redo: String?
}

/// What an undo or redo did, or why it did nothing. Also that a change did nothing, so that
/// there is nothing to undo of it.
struct UndoReport: Equatable {
    let text: String
    /// Whether the window shows the text too. VoiceOver always says it.
    let isShown: Bool
    let kind: MessageKind

    var spokenText: String { kind.spoken(text) }
}

/// What the menu, the messages and VoiceOver say about undo.
enum UndoText {
    static func name(_ action: UndoHistory.Action, labels: ColorLabelText) -> String {
        switch action {
        case .setLabel(let label):
            labels.names[label] == nil ? "Set \(labels.name(for: label)) Label" : "Set Label \(labels.quoted(label))"
        case .removeLabel: "Remove Label"
        case .labelFolders(let label, let count):
            name(label.map(UndoHistory.Action.setLabel) ?? .removeLabel, labels: labels)
                + (label == nil ? " from " : " on ") + (count == 1 ? "Folder" : "\(count.formatted()) Folders")
        case .rate(.unrated): "Remove Rating"
        case .rate(.rejected): "Reject"
        case .rate(.stars): "Set Rating"
        case .addKeywords(let count):
            count == 1 ? "Add Keyword" : "Add Keywords"
        case .moveKeywords(let count):
            count == 1 ? "Move Keyword" : "Move Keywords"
        case .removeKeyword:
            "Remove Keyword"
        case .renameKeyword:
            "Rename Keyword"
        case .deleteKeyword:
            "Delete Keyword"
        case .collections(let action, let isFolder):
            "\(verb(action)) \(isFolder ? "Collection Folder" : "Smart Collection")"
        }
    }

    private static func verb(_ action: UndoHistory.CollectionAction) -> String {
        switch action {
        case .create: "New"
        case .duplicate: "Duplicate"
        case .rename: "Rename"
        case .move: "Move"
        case .edit: "Edit"
        case .delete: "Delete"
        }
    }

    /// The name of a step in quotes. A name inside it gets single ones.
    private static func quoted(_ action: UndoHistory.Action, _ labels: ColorLabelText) -> String {
        let name = name(action, labels: labels).replacing("“", with: "‘").replacing("”", with: "’")
        return "“\(name)”"
    }

    /// - Parameter folderName: That of the first folder whose label changed, if the change was about folders.
    static func report(
        _ result: UndoHistory.Result, _ direction: UndoDirection, folderName: String? = nil, labels: ColorLabelText
    ) -> String {
        let name = quoted(result.action, labels)
        if case .collections(let change) = result.undone.change {
            return report(change, refusal: result.undone.refusal, name, direction)
        }
        if case .folderLabels(let change) = result.undone.change, case .labelFolders(_, let count) = result.action {
            return report(change, of: count, leftOut: result.undone.leftOutCount, name, folderName, direction)
        }
        let count = result.undone.change.photoCount
        let leftOut = result.undone.leftOutCount
        if let taken = result.undone.takenName {
            return "Couldn't \(verb(direction)) \(name), because another keyword is called “\(taken.text)” by now."
        }
        let done: String
        if leftOut > 0 || !result.undone.notMoved.isEmpty, result.undone.change.isEmpty {
            done = "Couldn't \(verb(direction)) \(name)."
        } else {
            let target = count > 0 ? " for \(KeywordText.photos(count, others: result.undone.change.otherCount))" : ""
            done = "\(direction == .undo ? "Undid" : "Redid") \(name)\(target)."
        }
        let renamed = result.undone.newNames.map {
            " “\($0.before.text)” is called “\($0.after.text)” now, because another keyword has its name."
        }.joined() + result.undone.notMoved.map {
            " “\($0.text)” stays where it is, because its former place is taken, gone or inside it now."
        }.joined()
        let leftOutText = switch (leftOut, result.undone.leftOutOtherCount) {
        case (0, _): ""
        case (1, 0): " 1 photo or video was left out, because its file, label, rating or keywords have changed since."
        case (_, 0): " \(KeywordText.photos(leftOut)) were left out, because their files, labels, ratings or keywords have changed since."
        case (1, _): " 1 file was left out, because it, its label, rating or keywords have changed since."
        default: " \(KeywordText.files(leftOut)) were left out, because they, their labels, ratings or keywords have changed since."
        }
        return done + renamed + leftOutText
    }

    /// The labels of folders. Only a single one is named, and only if some of several were left out is the
    /// number of the others said, because the name of the step has it.
    ///
    /// - Parameter count: How many folders the user's change was about.
    private static func report(
        _ change: FolderLabelChange, of count: Int, leftOut: Int, _ name: String, _ folderName: String?,
        _ direction: UndoDirection
    ) -> String {
        if change.folders.isEmpty, leftOut == 0 {
            return "Nothing was \(direction == .undo ? "undone" : "redone"), because "
                + (count == 1 ? "the folder already has that label." : "the folders already have those labels.")
        }
        let done = if change.folders.isEmpty {
            "Couldn't \(verb(direction)) \(name)."
        } else {
            (direction == .undo ? "Undid " : "Redid ") + name
                + (count == 1 ? folderName.map { " for “\($0)”" } ?? ""
                    : change.folders.count < count ? " for \(LibrarySummaryText.foldersText(change.folders.count))" : "")
                + "."
        }
        let leftOutText = switch leftOut {
        case 0: ""
        case 1: " 1 folder was left out, because it is gone from the catalog or has another label by now."
        default:
            " \(LibrarySummaryText.foldersText(leftOut)) were left out, because they are gone from the catalog or have other labels by now."
        }
        return done + leftOutText
    }

    static func failure(
        _ action: UndoHistory.Action?, _ direction: UndoDirection, _ error: any Error, labels: ColorLabelText
    ) -> String {
        let failure = "Couldn't \(verb(direction)) \(action.map { quoted($0, labels) } ?? "the last change")"
        return switch error {
        case CatalogError.macFull:
            "\(failure), because there isn't enough space on this Mac. Free some space, then try again."
        case CatalogError.damaged: "\(failure), because the catalog is damaged."
        default: "\(failure). Try again."
        }
    }

    /// For the questions before something is deleted or replaced.
    static let canUndo = "You can undo it until you quit chidori."

    /// When the change before it failed.
    static func nothingDone(_ direction: UndoDirection) -> String {
        "Nothing was \(direction == .undo ? "undone" : "redone"), because the change before failed."
    }

    /// When the user pressed Undo in a message that was about an older change by then.
    static let changedSince = "Nothing was undone, because something else was changed since then."

    /// When the change before it left everything as it was.
    static func nothingToTakeBack(_ direction: UndoDirection) -> String {
        "Nothing was \(direction == .undo ? "undone" : "redone"), because the change before didn't change anything."
    }

    /// Without the period at the end, as VoiceOver says it.
    ///
    /// - Parameter count: How many photos and videos were to get the label, or to lose theirs.
    static func alreadyLabeled(_ label: Label?, _ count: Int, labels: ColorLabelText) -> String {
        let reason = if let label {
            (count == 1 ? "it already has " : "all of them already have ") + (labels.names[label] == nil
                ? "a \(labels.labelTextInSentence(for: label))" : "the label \(labels.quoted(label))")
        } else {
            count == 1 ? "it has no label" : "none of them has a label"
        }
        return "Nothing changed, because \(reason)"
    }

    /// The same for a rating.
    static func alreadyRated(_ rating: Rating, _ count: Int) -> String {
        let reason = switch rating {
        case .unrated: count == 1 ? "it has no rating" : "none of them has a rating"
        case .rejected: count == 1 ? "it is already rejected" : "all of them are already rejected"
        case .stars:
            "\(count == 1 ? "it already has" : "all of them already have") \(RatingText.name(for: rating))"
        }
        return "Nothing changed, because \(reason)"
    }

    private static func verb(_ direction: UndoDirection) -> String {
        direction == .undo ? "undo" : "redo"
    }
}
