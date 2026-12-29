// Covers what the details say about work that goes on (issue #1047, without scenarios for now).
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let root = try? RelativePath("home/Photos")

private func checking(
    _ progress: CheckProgress?, isRunning: Bool = true, isFolderOpening: Bool = false, wait: NASWait? = nil
) -> WorkLines {
    WorkLines(checking: progress, isRunning: isRunning, isFolderOpening: isFolderOpening, wait: wait, root: root)
}

@Test func anIndexJobSaysHowFarItIsAndWhere() throws {
    let progress = IndexProgress(
        finishedFolderCount: 1_200, foundFolderCount: 4_000, mediaCount: 1,
        readingFolder: try RelativePath("home/Photos/Travel/京都の旅行"))
    let lines = WorkLines(indexing: progress, wait: nil, root: root)
    #expect(lines.amount == "\(1_200.formatted()) of \(4_000.formatted()) folders · 1 photo or video so far")
    #expect(lines.place == .folder("京都の旅行", inside: ["Travel"]))
    #expect(WorkLines(indexing: progress, wait: .thumbnails, root: root).place == .note("Waiting for thumbnails"))
    let atFirst = WorkLines(indexing: nil, wait: nil, root: root)
    #expect(atFirst.amount == nil && atFirst.place == nil)
}

@Test func aCheckSaysHowFarItIsAndWhere() throws {
    let rome = CheckProgress(
        .folders(finished: 10_400, found: 40_000), readingFolder: try RelativePath("home/Photos/Italy/Rome"))
    #expect(checking(rome).amount == "\(10_400.formatted()) of \(40_000.formatted()) folders")
    #expect(checking(rome).place == .folder("Rome", inside: ["Italy"]))
    #expect(checking(rome, wait: .answer).place == .note("Waiting for the NAS"))
    // The numbers stay while it makes way, and nothing is said about the NAS.
    let waiting = checking(rome, isRunning: false, isFolderOpening: true, wait: .answer)
    #expect(waiting.amount == checking(rome).amount)
    #expect(waiting.place == .note("Waiting until the open folder is checked"))
    #expect(checking(rome, isRunning: false).place == .note("Goes on in a moment"))

    #expect(checking(CheckProgress(.folders(finished: 0, found: 1), readingFolder: root)).place
        == .folder("Photos", inside: []))
    #expect(checking(CheckProgress(.folders(finished: 7, found: 7))).place == .note("Looking for moved photos"))
    #expect(checking(CheckProgress(.folders(finished: 0, found: 7))).place == nil)
    #expect(checking(nil).amount == nil && checking(nil).place == nil)
}

@Test func aCheckSaysHowManyFoldersItHasAsked() {
    let some = checking(CheckProgress(.folderTimes(asked: 1_200, found: 40_000)))
    #expect(some.amount == "\(1_200.formatted()) of \(40_000.formatted()) folders")
    #expect(some.place == .note("Looking for changed folders"))
    // If none has changed, no folder is listed after that.
    #expect(checking(CheckProgress(.folderTimes(asked: 7, found: 7))).place == .note("Looking for moved photos"))
    #expect(checking(CheckProgress(.folderTimes(asked: 0, found: 0))).amount == nil)
}

@Test func readingPhotosCountsLabeledOnesAndThenTheOthers() {
    func amount(_ labeled: Int, _ others: Int) -> String? {
        checking(CheckProgress(.photos(labeled: labeled, others: others))).amount
    }
    #expect(amount(1, 0) == "1 labeled photo read")
    #expect(amount(0, 2) == "2 photos read")
    #expect(amount(1_240, 12_400) == "\(1_240.formatted()) labeled photos and \(12_400.formatted()) others read")
}

/// "Travel" and "Travels" begin the same, but one isn't in the other.
@Test func aFolderBesideTheRootFolderKeepsItsName() throws {
    #expect(checking(CheckProgress(
        .folders(finished: 0, found: 1), readingFolder: try RelativePath("home/Photos 2/Rome"))).place
        == .folder("Rome", inside: []))
}

@Test func theDetailsSayWhenTheCatalogWasBackedUp() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = PreviewFixtures.backupFolder
    let time = now.formatted(date: .omitted, time: .shortened)
    func line(_ status: CatalogBackupStatus) -> String? { CatalogBackupText.lastBackupLine(status, now: now) }
    #expect(line(CatalogBackupStatus(folder: folder, lastBackup: now)) == "Last backup: today at \(time)")
    #expect(line(CatalogBackupStatus(folder: folder)) == "Last backup: none yet")
    #expect(line(CatalogBackupStatus(folder: nil)) == "Last backup: none yet")
    #expect(line(CatalogBackupStatus(folder: folder, isFolderOff: true, lastBackup: now))
        == "Backups are off. Last backup: today at \(time)")
    // Only in a place that is on.
    #expect(line(CatalogBackupStatus(
        folder: folder, isFolderOff: true, lastBackup: now, iCloud: ICloudCopyStatus(isOn: true, lastCopy: now)))
        == "Last backup: none yet")
    #expect(line(CatalogBackupStatus(
        folder: folder, isFolderOff: true, iCloud: ICloudCopyStatus(isOn: true, lastUploaded: now)))
        == "Last backup: today at \(time)")
    // A failure doesn't say when the last one was, but one that is late does.
    #expect(line(CatalogBackupStatus(folder: folder, lastBackup: now, failure: .nasFull)) != nil)
    #expect(line(CatalogBackupStatus(folder: folder, lastBackup: now, isOverdue: true)) == nil)
    #expect(line(CatalogBackupStatus(folder: folder, lastBackup: now, isCatalogDamaged: true)) == nil)
}

@MainActor
@Test func nothingInTheDetailsJumpsWhileTheWorkMovesOn() throws {
    let model = PreviewFixtures.makeCheckingModel()
    let snapshot = try #require(model.currentSnapshot)
    let long = "Library/" + Array(repeating: "A folder with a long name", count: 12).joined(separator: "/")
    let moments = [
        WorkMoment(),
        WorkMoment(check: CheckProgress(
            .folders(finished: 1, found: 2), readingFolder: try RelativePath("Library/京都の旅行と古いお寺"))),
        WorkMoment(check: CheckProgress(.photos(labeled: 1, others: 2), readingFolder: try RelativePath(long))),
        WorkMoment(wait: .answer),
    ]
    let backups = [nil, CatalogBackupProgress(step: .sending, percent: 42, timeLeft: TimeLeft(seconds: 125))]
    var heights: Set<CGFloat> = []
    for moment in moments {
        for backup in backups {
            let window = OffscreenWindow(LibraryDetails(
                model: model, snapshot: snapshot, work: moment, backup: backup) { _ in })
            defer { window.close() }
            heights.insert(window.contentHeight)
        }
    }
    #expect(heights.count == 1)
}
#endif
