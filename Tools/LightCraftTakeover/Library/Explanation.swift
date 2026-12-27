import ChidoriDomain
import Foundation
import GRDB

/// What went wrong, in plain words, and what the maintainer can do about it.
///
/// Without `default` for the refusals of this program, so that nobody can add one without a text.
public func explanation(of error: any Error) -> String {
    switch error {
    case let refusal as LibraryRefusal: refusal.text
    case let refusal as TakeoverRefusal: refusal.text
    case let refusal as SwapRefusal: refusal.text
    default:
        "\(cause(of: error)) Look whether the disks are connected and have free space, and start this again. "
            + "If it happens again, nothing is lost, but this program has a mistake."
    }
}

/// What macOS or SQLite says about an error that isn't one of this program's own refusals.
func cause(of error: any Error) -> String {
    if let error = error as? DatabaseError { return "SQLite can't go on: \(error.message ?? "it says no more")." }
    let error = error as NSError
    return switch error.domain {
    case NSPOSIXErrorDomain: "macOS says: \(String(cString: strerror(Int32(error.code))))."
    case NSCocoaErrorDomain: error.localizedDescription
    // Swift would only give the name of the type. The number tells whoever repairs this which one it is.
    default: "Something happened that this program doesn't expect (error \(error.code))."
    }
}

private func quoted(_ name: String) -> String { "“\(visible(name))”" }

private extension LibraryRefusal {
    static let otherBuild = "Another build of LightCraft has written it, or it is damaged. This program only knows the build that it was made for, "
        + "so don't go on with another one. "

    var text: String {
        switch self {
        case .notALibrary: "There is no LightCraft library in that folder. Name the folder that has the file catalog.snap in it."
        case .noLockFile: "The library has no file catalog.lock, which LightCraft makes. Open the library in LightCraft once, quit it, and start this again."
        case .isOpen: "LightCraft or another program has the library open. Quit it, and start this again."
        case .notAFile(let name): "\(quoted(name)) in the library is a link or a folder, not a file. Name the library itself, and not one that is only linked to."
        case .failed(let what, let number):
            "macOS refused something: \(visible(what)) (\(String(cString: strerror(number)))). Look whether the folder for the runs is on the same disk as "
                + "the library, whether that disk has free space, and whether Terminal may read the library. Then start this again."
        case .copyExists: "The folder for the copy is there already. Delete it if it is from an earlier try, or name another one."
        case .copyInsideLibrary: "The folder for the runs is inside the library, which would change it. Name one outside of it."
        case .unfinishedMoves(let count):
            "LightCraft was stopped while it moved files (\(count) notes about it are left). Connect all disks and the NAS, open the library in LightCraft, quit it, and start this again."
        case .unreadable(let file, let byte): "\(quoted(file)) can't be read from byte \(byte) on. " + Self.otherBuild + "Open and quit LightCraft once, and start this again."
        case .unknownFormat(let file, let format): "\(quoted(file)) is something else than a LightCraft catalog (\(quoted(format))). Name the folder of the library."
        case .unsupportedVersion(let file, let version): "\(quoted(file)) has the format \(version). " + Self.otherBuild + "Somebody has to teach it the other format first."
        case .unknownKey(let file, let key): "\(quoted(file)) has something that this program doesn't know, \(quoted(key)). " + Self.otherBuild + "Somebody has to teach it that first."
        case .repeatedKey(let file, let key): "\(quoted(file)) has \(quoted(key)) twice. " + Self.otherBuild + "Open and quit LightCraft once, and start this again."
        case .missingKey(let file, let key): "\(quoted(file)) lacks \(quoted(key)). " + Self.otherBuild + "Open and quit LightCraft once, and start this again."
        case .photosInBothPlaces: "The library has photos in two places at once. " + Self.otherBuild + "Choose File > Optimize Library in LightCraft, quit it, and start this again."
        case .invalidSegmentList(let name): "The library's list of its files is wrong at \(quoted(name)). " + Self.damaged
        case .damagedSegment(let name, let damage): "The file \(quoted(name)) of the library \(damage.text). " + Self.damaged
        case .wrongPhotoCount(let expected, let found): "The library says that it has \(expected) photos, but has \(found). " + Self.damaged
        case .unreadableLogLine(let line): "Line \(line) of the library's catalog.log can't be read. " + Self.log
        case .missingChange(let line): "Changes are missing before line \(line) of the library's catalog.log. " + Self.log
        case .impossibleChange(let line): "Line \(line) of the library's catalog.log changes something that isn't there. " + Self.log
        case .wrongID(let record, let id): "The \(record.text) with the number \(id) is stored under another number. " + Self.damaged
        case .unorderedID(let record, let id): "The \(record.text) with the number \(id) is in the wrong place, so one could be there twice. " + Self.damaged
        case .usedNextID(let record): "The next number for a new \(record.text) is one that is used already. " + Self.damaged
        case .invalidParent(let album): "The collection with the number \(album) is in a folder that isn't there. " + Self.damaged
        case .albumInsideItself(let album): "The collection with the number \(album) is inside itself. " + Self.damaged
        case .unknownValue(let field, let value):
            "The library has \(quoted(value)) for \(quoted(field)), which this program doesn't know. " + Self.otherBuild + "Somebody has to teach it that first."
        }
    }

    static let damaged = "It is damaged, or was changed while it was copied. Open it in LightCraft, look whether your photos are there, choose File > Optimize Library, "
        + "quit LightCraft, and start this again."
    static let log = "The last changes may be missing. Open the library in LightCraft, choose File > Optimize Library, quit LightCraft, and start this again."
}

private extension SegmentDamage {
    var text: String {
        switch self {
        case .missing: "isn't there"
        case .size: "has another size than LightCraft has noted"
        case .checksum: "has other content than LightCraft has noted"
        case .photoCount: "has another number of photos than LightCraft has noted"
        case .idRange: "has a photo that belongs into another file"
        }
    }
}

private extension LibraryRecord {
    var text: String {
        switch self {
        case .photo: "photo"
        case .album: "collection"
        case .stack: "stack"
        }
    }
}

private extension TakeoverRefusal {
    var text: String {
        switch self {
        case .programsOpen(let names): "Quit \(names.joined(separator: " and ")) first, and start this again."
        case .catalogOpen: "Some program has the catalog open. Quit chidori, and start this again."
        case .notACatalog: "There is no catalog of chidori at that place. Name the file catalog.sqlite itself."
        case .otherCatalogNumber(let found, let expected):
            "The catalog has the number \(found), and this program knows number \(expected). "
                + (found < expected ? "Install the chidori of this version, open it once, quit it, and start this again."
                    : "Use this program from the same version as the installed chidori.")
        case .catalogDamaged:
            "The catalog is damaged, or it isn't one of chidori. Open chidori and see what it says. docs/RELEASING.md says how to restore a backup."
        case .catalogWithoutLogs:
            "The catalog can't be read, because the files catalog.sqlite-wal and catalog.sqlite-shm aren't next to it. "
                + "Start and quit chidori once, which makes them. Then start this again."
        case .noRootFolder: "chidori has no photo library yet. Open it, choose the folder on the NAS, let it index the folders that you want, and start this again."
        case .invalidMountPoint(let path): "\(quoted(path)) isn't a full path. Name the place where the Mac shows the NAS, such as /Volumes/photos."
        case .anotherRun: "Another run, or “place” or “back”, uses the folder for the runs. Wait until it is done, and start this again."
        case .runsBesideTheCatalog:
            "The folder for the runs is in the folder of the catalog, which is moved aside when a run is put in place. "
                + "Move the folder for the runs elsewhere, or name another one, and start this again."
        case .unknownKeywordsToLeaveOut(let lines):
            "\(lines.count) lines in \(Takeover.File.leaveOut) aren't a keyword of the library: \(lines.map(visible).joined(separator: ", ")). "
                + "Write them as they are in \(Takeover.File.completeReportText), or delete the lines. Then start this again."
        case .keywordNames(let problems):
            "\(problems.count) keywords can't have the same name in chidori. They are in \(RunFolder.keywordProblems) in the folder for the runs. "
                + "Rename them in LightCraft, or write them into \(Takeover.File.leaveOut) there. Then start this again."
        case .takenIsMissing:
            "This catalog comes from an earlier run, but there is no \(Takeover.File.taken) in the folder for the runs. "
                + "Without it, everything that was removed in chidori since would come back. "
                + "Copy it from the folder of the run that was put in place, such as run-1/\(Takeover.File.taken), into the folder itself."
        case .notTheCatalogOfTheLastRun:
            "The catalog and \(Takeover.File.taken) in the folder for the runs aren't from the same run. "
                + "Put the one there that is in the folder of the run that this catalog came from. "
                + "If it didn't come from any run, move the one in the folder elsewhere."
        case .interruptedMove(let command, let run):
            "“\(command)” was interrupted for \(run). Start that once more: just take-over \(command) CATALOG FOLDER/\(run)\(command == "place" ? " --backups BACKUPS" : ""). It finishes or undoes it. Then start this again."
        }
    }
}

private extension SwapRefusal {
    var text: String {
        switch self {
        case .programsOpen(let names): "Quit \(names.joined(separator: " and ")) first, and start this again."
        case .notARun: "That isn't the folder of a run. Name one such as run-1, in the folder for the runs."
        case .notChecked: "This run wasn't checked yet. Do that first: just take-over-check FOLDER/run-1"
        case .checkFailed: "The check of this run failed. Read check.txt in its folder, which says why, and make a new run."
        case .changedSinceTheCheck(let name): "\(name) isn't the file that was checked. Let the run be checked again, or make a new one."
        case .catalogChanged:
            "The catalog was changed since this run made its copy, and the changes would be lost. Opening chidori can be enough for that. Make a new run, check it, and put that in place."
        case .alreadyInPlace: "This run was put in place before, and the catalog from before it is still beside it. Take it back first if you want to do it again."
        case .notInPlace: "This run isn't in place, so there is nothing to take back. Name the run that is in place."
        case .anotherRunInPlace: "Another run was put in place since. Take that one back first."
        case .noBackup(let folder):
            "There is no backup of chidori in \(quoted(folder)). Name the folder that chidori shows in Settings. If there is none yet, open chidori, choose Back Up Now, "
                + "quit it, and make a new run."
        case .oldBackup(let name, let hours):
            "The newest backup of chidori, \(name), is \(hours) hours old. Open chidori, choose Back Up Now in Settings, quit it, and make a new run."
        case .interruptedForAnotherCatalog(let catalog):
            "An earlier “place” or “back” was interrupted, and it was for the catalog \(quoted(catalog)). Start this again with that path."
        case .folderIsGone(let folder):
            "\(quoted(folder)) isn't there. This program never leaves it like that, so it was moved or renamed by something else. "
                + "Look for the folders beside it whose names begin the same, give the right one this name again, and start this again."
        case .unfinished(let state):
            "“\(state.command)” stopped in the middle, because of this: \(state.why) Nothing is lost. chidori's catalog is \(quoted(state.catalog)), and it is "
                + (state.isMoved == (state.command == "place") ? "the one of \(state.run). " : "the one from before \(state.run). ")
                + (state.other.map { "Beside it is \(quoted($0)). Leave it there. " } ?? "")
                + "Look whether the disks are connected and have free space, and start the same command again. It finishes or undoes the rest."
        }
    }
}
