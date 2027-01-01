// Covers "The window says what the check found" and "The message doesn't hide what wasn't checked" in
// features/app/check-folder.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let hint = " If photos were moved to another folder, check that one too."

/// Stands for spaces that keep a number and what it counts on one line.
private func withSpaces(_ text: String) -> String { text.replacing("_", with: "\u{A0}") }

@Test(arguments: [
    ([:], "Checked “Italy”: no changes.", MessageKind.note),
    ([\.newCount: 3, \.missingCount: 1], "Checked “Italy”: 3_new_photos, 1_missing.", .done),
    ([\.movedCount: 1], "Checked “Italy”: 1_moved_photo.", .done),
    ([\.newCount: 1, \.movedCount: 2, \.changedCount: 3, \.missingCount: 4, \.returnedCount: 5],
     "Checked “Italy”: 1_new_photo, 2_moved, 3_changed, 4_missing, 5_found_again.", .done),
    ([\.returnedCount: 2], "Checked “Italy”: 2_photos_found_again.", .done),
    ([\.renamedFolderCount: 1], "Checked “Italy”: 1_renamed_folder.", .done),
    ([\.missingFolderCount: 1], "Checked “Italy”: 1_missing_folder.", .done),
    ([\.missingCount: 1, \.newFolderCount: 1, \.missingFolderCount: 2, \.returnedFolderCount: 1],
     "Checked “Italy”: 1_missing_photo, 1_new_folder, 2_missing_folders, 1_folder_found_again.", .done),
    ([\.newCount: 1, \.waitingFolderCount: 2],
     "Checked “Italy”: 1_new_photo. 2_folders wait to be indexed and weren't checked.", .done),
] as [([WritableKeyPath<FolderCheckReport, Int> & Sendable: Int], String, MessageKind)])
@MainActor
func theResultOfACheckIsOneShortMessage(
    counts: [WritableKeyPath<FolderCheckReport, Int> & Sendable: Int], text: String, kind: MessageKind
) {
    var report = FolderCheckReport(folderIDs: [2], checkedFolderCount: 1)
    for (path, count) in counts { report[keyPath: path] = count }
    let shown = ShownCheck()
    shown.show(report, of: "“Italy”", unreadable: "0 folders")
    #expect(shown.result?.text == withSpaces(text))
    #expect(shown.result?.kind == kind)
}

private func folder(_ id: Int64, _ name: String) throws -> Folder {
    try Folder(
        id: id, volumeID: 1, parentID: 1, path: try RelativePath("Library/" + name), indexState: .stale,
        isMissing: true
    )
}

/// The folders that were chosen are missing, not something inside them. Nobody looked at one that is gone.
@Test(arguments: [
    (0, 0, ["Italy"], false, "“Italy” is missing.", MessageKind.note),
    (0, 0, ["Italy"], true, "“Italy” is missing." + hint, .note),
    (0, 0, ["Italy", "Spain"], true, "2_folders are missing." + hint, .note),
    (1, 0, ["Italy"], false, "Checked 2_folders: no changes. “Italy” is missing.", .note),
    (0, 3, ["Italy"], false, "Checked 2_folders: 3_moved_photos. “Italy” is missing.", .done),
    (1, 1, [], true, "Checked 2_folders: 1_moved_photo." + hint, .done),
])
func aChosenFolderThatIsMissingIsNamed(
    checked: Int, moved: Int, missing: [String], mayHaveMovedAway: Bool, text: String, kind: MessageKind
) throws {
    var report = FolderCheckReport(folderIDs: [2, 3], checkedFolderCount: checked)
    report.movedCount = moved
    report.missingFolders = try missing.enumerated().map { try folder(Int64($0.offset) + 2, $0.element) }
    report.mayHaveMovedAway = mayHaveMovedAway
    let result = FolderCheckResult(report: report, folders: withSpaces("2_folders"), unreadable: "0 folders")
    #expect(result.text == withSpaces(text))
    #expect(result.kind == kind)
}

/// "No changes" would be wrong if it could look at nothing.
@Test func aCheckThatCouldLookAtNothingSaysSo() {
    func text(_ change: (inout FolderCheckReport) -> Void) -> String {
        var report = FolderCheckReport(folderIDs: [2], checkedFolderCount: 0)
        change(&report)
        return FolderCheckResult(report: report, folders: "“Italy”", unreadable: "0 folders").text
    }
    #expect(text { _ in }
        == "There was nothing to check in “Italy”, because no folder there is completely indexed.")
    #expect(text { $0.waitingFolderCount = 1 } == withSpaces("1_folder waits to be indexed and wasn't checked."))
}

/// The folder 2 is Italy, which was chosen, and 3 is in it.
@Test(arguments: [
    (0, [2], "“Italy”", "“Italy” couldn't be read."),
    (0, [2, 3], "2 folders", "2 folders couldn't be read."),
    (1, [3], "“Rome”", "Checked “Italy”: no changes. “Rome” couldn't be read."),
    (1, [2], "“Italy”", "Checked “Italy”: no changes. “Italy” itself couldn't be read."),
])
func aFolderThatCouldNotBeReadIsNamed(checked: Int, ids: [Int64], name: String, text: String) {
    var report = FolderCheckReport(folderIDs: [2], checkedFolderCount: checked)
    report.unreadableFolderIDs = ids
    let result = FolderCheckResult(report: report, folders: "“Italy”", unreadable: name)
    #expect(result.text == text)
    #expect(result.kind == .problem)
}

@MainActor
@Test func theCheckOfChosenFoldersIsShownBeforeTheOneThatMadeWay() {
    let shown = ShownCheck()
    #expect(shown.kind == .user && shown.kind.stop == .stopRescan)
    shown.isAutomatic = true
    #expect(shown.kind == .automatic && shown.kind.stop == .stopRescan)
    shown.isLookingForChanges = false
    #expect(shown.kind == .onlyReadingPhotos)
    shown.folders = "“Italy”"
    #expect(shown.kind == .folders("“Italy”"))
    #expect(shown.kind.stop == .stopFolderCheck)
    shown.folders = nil
    #expect(shown.kind == .onlyReadingPhotos && shown.kind.stop == .stopReading)
}
