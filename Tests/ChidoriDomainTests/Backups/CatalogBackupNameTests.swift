// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
@testable import ChidoriDomain

private let day: TimeInterval = 24 * 60 * 60
/// 2027-01-05T19:00:00Z
private let january5 = Date(timeIntervalSince1970: 1_799_175_600)

private func backup(_ days: Double, _ number: Int = 1) -> CatalogBackupName {
    CatalogBackupName(time: january5 + days * day, catalogNumber: number)
}

@Test func aBackupIsNamedAfterItsTimeInUTCAndItsCatalogNumber() throws {
    let name = CatalogBackupName(time: january5 + 0.9, catalogNumber: 12)

    #expect(name.fileName == "chidori-20270105T190000Z-catalog-v12.sqlite")
    #expect(CatalogBackupName(fileName: name.fileName) == name)
}

@Test func sortingBackupsByNameSortsThemByTime() {
    let names = [backup(0, 9), backup(1, 10), backup(30, 2), backup(400, 11)].map(\.fileName)

    #expect(names.shuffled().sorted() == names)
}

@Test(arguments: [
    "", "chidori", "catalog.sqlite", "chidori-.sqlite",
    "chidori-0.0.2-catalog-v1-20270105T190000Z.sqlite",
    "chidori-20270105T190000Z-catalog-v1.sqlite-wal",
    "chidori-20270105T190000Z-catalog-v1 copy.sqlite",
    "chidori-20270105T190000Z-catalog-v01.sqlite",
    "chidori-20270105T190000Z-catalog-v+1.sqlite",
    "chidori-20270105T190000Z-catalog-v.sqlite",
    "chidori-20270105T190000Z-catalog-v1-catalog-v1.sqlite",
    "chidori-20270105T190000-catalog-v1.sqlite",
    "chidori-20270105T190000+0100-catalog-v1.sqlite",
    "chidori-2027-01-05T19:00:00Z-catalog-v1.sqlite",
    "chidori-20271305T190000Z-catalog-v1.sqlite",
    "chidori-20270230T190000Z-catalog-v1.sqlite",
    "Chidori-20270105T190000Z-catalog-v1.sqlite",
    "._chidori-20270105T190000Z-catalog-v1.sqlite",
    "chidori-20270105T190000Z-catalog-v1.sqlite.unfinished",
])
func namesThatOnlyLookSimilarAreNotBackups(fileName: String) {
    #expect(CatalogBackupName(fileName: fileName) == nil)
    #expect(!CatalogBackupName.isUnfinished(fileName: fileName))
}

@Test func anUnfinishedCopyIsRecognizedAndIsNotABackup() {
    let id = UUID()
    let unfinished = backup(0).unfinishedFileName(id: id)

    #expect(CatalogBackupName.isUnfinished(fileName: unfinished))
    #expect(CatalogBackupName(fileName: unfinished) == nil)
    #expect(!unfinished.hasSuffix(".sqlite"))
    #expect(!CatalogBackupName.isUnfinished(fileName: "my notes.\(id).unfinished"))
    #expect(!CatalogBackupName.isUnfinished(fileName: unfinished + " copy"))
    #expect(!CatalogBackupName.isUnfinished(fileName: unfinished.lowercased()))
}

@Test func aSecondBackupInTheSameSecondGetsTheNextFreeOne() {
    let first = backup(0)
    let second = CatalogBackupName(time: january5, catalogNumber: 2, notUsedIn: [first])
    let third = CatalogBackupName(time: january5, catalogNumber: 1, notUsedIn: [first, second])

    #expect(second.time == january5 + 1)
    #expect(third.time == january5 + 2)
}

@Test func onlyTheFiveNewestBackupsAreKept() {
    let existing = [backup(3), backup(-1), backup(1), backup(0), backup(2), backup(4)]

    #expect(Set(CatalogBackupName.outdated(among: existing, after: backup(5))) == [backup(-1), backup(0)])
    #expect(CatalogBackupName.outdated(among: [backup(1), backup(2)], after: backup(3)).isEmpty)
}

/// Otherwise the backups from the future would stay forever, and each new one
/// would push out the one before it.
@Test func backupsFromTheFutureAreRemovedFirstAndNeverTheNewOne() {
    let future = (1_000..<1_005).map { backup(Double($0)) }
    var kept = future
    for number in 0..<10 {
        let new = backup(Double(number))
        let removed = CatalogBackupName.outdated(among: kept, after: new)
        #expect(!removed.contains(new))
        kept = (kept + [new]).filter { !removed.contains($0) }
        #expect(kept.count == 5)
        #expect(kept.contains(new))
    }

    #expect(Set(kept) == Set((5..<10).map { backup(Double($0)) }))
}
