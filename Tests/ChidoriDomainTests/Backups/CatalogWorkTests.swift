// Covers "I change a lot" and what follows it in features/catalog/catalog-backup.feature.
import Foundation
import Testing
@testable import ChidoriDomain

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let minute: TimeInterval = 60

/// Asks both kinds of history, which have the same rule.
private func isDue(
    _ work: CatalogWork, lastBackup: Date, workThen: Int = 0, at time: Date = now
) -> Bool {
    let onNAS = CatalogBackupHistory(lastBackup: lastBackup, workAtBackup: workThen).isDue(at: time, after: work)
    let inICloud = ICloudCopyHistory(turnedOn: lastBackup, lastCopy: lastBackup, workAtCopy: workThen)
        .isDue(at: time, after: work)
    #expect(onNAS == inICloud)
    return onNAS
}

@Test(arguments: [
    // Photos, minutes since the last change, and minutes since the last backup.
    (500, 3, 60, true),
    (10_000, 3, 60, true),
    (499, 600, 600, false),
    (500, 2.9, 600, false),
    (10_000, 0, 600, false),
    (500, 59, 59, false),
    // The daily one doesn't care.
    (0, 0, 24 * 60, true),
] as [(Int, Double, Double, Bool)])
func anotherBackupIsDueAfterMuchWorkOnceNothingChanges(
    photos: Int, sinceChange: Double, sinceBackup: Double, expected: Bool
) {
    let work = CatalogWork(photoCount: photos, lastChange: now - sinceChange * minute)
    #expect(isDue(work, lastBackup: now - sinceBackup * minute) == expected)
}

@Test func onlyWhatChangedSinceTheLastBackupCounts() {
    var work = CatalogWork()
    work.add(photos: 10_000, at: now)
    var backups = CatalogBackupHistory(lastBackup: now - 120 * minute)
    var copies = ICloudCopyHistory(turnedOn: now - 120 * minute, lastCopy: now - 120 * minute)
    let first = now + 3 * minute
    #expect(backups.isDue(at: first, after: work) && copies.isDue(at: first, after: work))

    backups.add(backupFrom: first, work: work.photoCount)
    copies.add(copyFrom: first, work: work.photoCount)
    let later = first + 23 * 60 * minute
    #expect(!backups.isDue(at: later, after: work) && !copies.isDue(at: later, after: work))
    work.add(photos: 499, at: first + minute)
    #expect(!backups.isDue(at: later, after: work) && !copies.isDue(at: later, after: work))
    work.add(photos: 1, at: first + minute)
    #expect(backups.isDue(at: later, after: work) && copies.isDue(at: later, after: work))
    copies.turnOff(at: later)
    #expect(!copies.isDue(at: later, after: work))
}

/// The clock was set back after the last change. Nobody knows how long ago that was.
@Test func aChangeInTheFutureHoldsNoBackupUp() {
    let work = CatalogWork(photoCount: 500, lastChange: now + 9_000 * minute)
    #expect(isDue(work, lastBackup: now - 60 * minute))
}

/// Another catalog file, as after a restored backup, and then the first one again.
@Test func anotherCatalogCountsAsMuchWork() {
    var work = CatalogWork()
    // The first one that this version opens is the one that was there before.
    work.open(catalog: 7, at: now)
    work.open(catalog: 7, at: now + minute)
    #expect(work == CatalogWork(catalogFileID: 7))
    for (number, file) in [UInt64(8), 7].enumerated() {
        let (time, before) = (now + Double(number + 2) * minute, work.photoCount)
        work.open(catalog: file, at: time)
        #expect(!isDue(work, lastBackup: now - 60 * minute, workThen: before, at: time))
        #expect(isDue(work, lastBackup: now - 60 * minute, workThen: before, at: time + 3 * minute))
    }
}

@Test func aChangeCountsItsPhotosAndOneWithoutAnyCountsOnce() throws {
    let photos = (1...3).map { KeywordChange.Photo(itemID: $0, fileSize: 1, modifiedAt: 1, keywordIDs: [4]) }
    let rome = Keyword(id: 4, parentID: nil, name: try KeywordName("Rome"))
    let label = ColorLabelChange.Photo(itemID: 1, fileSize: 1, modifiedAt: 1, before: nil, after: .red)
    let changes: [(UndoableChange, Int)] = [
        (.keywords(KeywordChange(.removed, photos: photos, deletedKeywords: [rome], matchCount: 0)), 3),
        (.keywords(KeywordChange(.removed, deletedKeywords: [rome], matchCount: 0)), 1),
        (.keywords(KeywordChange(.added, matchCount: 0)), 0),
        (.colorLabels(ColorLabelChange(photos: [label], matchCount: 0)), 1),
        (.ratings(RatingChange(photos: [], matchCount: 0)), 0),
        (.rename(KeywordRename(keywordID: 4, before: rome.name, after: try KeywordName("Roma"))), 1),
        (.rename(KeywordRename(keywordID: 4, before: rome.name, after: rome.name)), 0),
        (.folderLabels(FolderLabelChange(folders: (1...3).map { .init(folderID: $0, before: nil, after: .red) })), 3),
        (.folderLabels(FolderLabelChange(folders: [])), 0),
    ]
    for (change, count) in changes {
        #expect(change.workCount == count, "\(change)")
    }
}
