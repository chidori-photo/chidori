import ChidoriDomain
import Foundation
import LightCraftTakeover

/// Why nothing was done.
public enum NamesRefusal: Error, Equatable, Sendable {
    case programsOpen([String])
    case noRootFolder
    /// The folder has the runs of the takeover from LightCraft, which uses the same names for its files.
    case folderOfTheTakeover
    /// It is no file of `clean_names.py`, or of another kind.
    case wrongFile(String)
    case incompleteFile(String)
    /// It would be looked for in the folder that `just` starts programs in, which is the repository.
    case notAWholePath(String)
    /// `check.py` finds something else than this program, before anything was renamed.
    case checkDisagrees
    /// Nothing in the plan is sure and free.
    case nothingToRename
    case notARun
    /// `rename` or `undo` on the NAS was interrupted, and has to be started once more.
    case logUnfinished
    case logOfAnotherRun
    case nothingWasRenamed
    /// The copy of the catalog isn't the one that the names were looked up in.
    case catalogDiffers
}

/// What went wrong, in plain words, and what to do about it.
public func explanationOfNames(_ error: any Error) -> String {
    switch error {
    case let refusal as NamesRefusal: refusal.text
    // These two name commands of the takeover.
    case SwapRefusal.notChecked: "This run wasn't checked yet. Do that first: just clean-names-check RUN, with the folder that prepare has printed."
    // For the takeover, a new run is the way out of these. Here, the NAS has the new names already, and a run made after chidori
    // was opened again knows nothing about them.
    case SwapRefusal.checkFailed:
        "The check of this run failed. Read check.txt in its folder, which says why. Take back the names on the NAS with clean_names.py undo, and begin again."
    case SwapRefusal.catalogChanged:
        "The catalog was changed since this run made its copy, and the changes would be lost. Opening chidori can be enough for that. "
            + "Take back the names on the NAS with clean_names.py undo, and begin again."
    case SwapRefusal.oldBackup(let name, let hours):
        "The newest backup of chidori, \(visible(name)), is \(hours) hours old. Don't open chidori to make another one, because this run would be useless then. "
            + "If you did nothing in chidori after that backup, start this again with --without-backup instead of --backups and the folder."
    case SwapRefusal.noBackup(let folder):
        "There is no backup of chidori in “\(visible(folder))”. Name the folder that chidori shows in Settings. Don't open chidori for that, because this run would be "
            + "useless then. If there is no backup at all, take back the names on the NAS with clean_names.py undo, make one, and begin again."
    case TakeoverRefusal.interruptedMove(let command, let run):
        "“\(command)” was interrupted for \(run). Start that once more: just clean-names \(command) CATALOG FOLDER/\(run). It finishes or undoes it. Then start this again."
    default: explanation(of: error)
    }
}

private extension NamesRefusal {
    var text: String {
        switch self {
        case .programsOpen(let names): "Quit \(names.joined(separator: " and ")) first, and start this again."
        case .noRootFolder: "The catalog has no photo library yet. Name the catalog that chidori uses."
        case .folderOfTheTakeover: "This folder has the runs of the takeover from LightCraft. Name another one."
        case .wrongFile(let name): "“\(visible(name))” isn't the file that is needed here. README.md says which one comes from which command."
        case .incompleteFile(let name): "“\(visible(name))” isn't complete. Copy it from the NAS again."
        case .notAWholePath(let path): "“\(visible(path))” isn't a whole path. Write one that begins with a slash or with ~/."
        case .checkDisagrees:
            "The second check comes to another result than this program. So this run was removed again, and nothing may be renamed. "
                + "disagreement.txt in the folder for the runs says for which names. Take those out of the plan, and begin again with a new list."
        case .nothingToRename: "Nothing in the plan can get a new name."
        case .notARun: "That isn't the folder of a run. Name the one that prepare has printed."
        case .logUnfinished: "The log isn't complete. Start the last command on the NAS once more, which goes on with it, and copy the log again."
        case .logOfAnotherRun: "This log is about the names of another run. Name the run that the list on the NAS came from."
        case .nothingWasRenamed: "By this log, nothing has a new name now. So the catalog can stay as it is."
        case .catalogDiffers: "The copy of the catalog in this run isn't the one that the names were looked up in. Take back the names on the NAS, and make a new run."
        }
    }
}
