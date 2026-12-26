// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
@testable import ChidoriDomain

private let day: TimeInterval = 24 * 60 * 60
/// 2027-01-05T19:00:00Z
private let january5 = Date(timeIntervalSince1970: 1_799_175_600)

/// - Parameter count: Nil stands for a backup from before the names said it.
private func backup(_ days: Double, _ number: Int = 1, count: Int? = 100) -> CatalogBackupName {
    CatalogBackupName(time: january5 + days * day, catalogNumber: number, annotationCount: count)
}

@Test func aBackupIsNamedAfterItsTimeInUTCAndItsCatalogNumber() throws {
    let name = CatalogBackupName(time: january5 + 0.9, catalogNumber: 12)

    #expect(name.fileName == "chidori-20270105T190000Z-catalog-v12.sqlite")
    #expect(CatalogBackupName(fileName: name.fileName) == name)
}

@Test func aBackupIsAlsoNamedAfterItsLabelsAndKeywords() {
    let name = CatalogBackupName(time: january5, catalogNumber: 12, annotationCount: 1_234)

    #expect(name.fileName == "chidori-20270105T190000Z-catalog-v12-1234-labels-and-keywords.sqlite")
    #expect(CatalogBackupName(fileName: name.fileName) == name)
    #expect(CatalogBackupName.isUnfinished(fileName: name.unfinishedFileName(id: UUID())))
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
    "chidori-20270105T190000Z-catalog-v1-5.sqlite",
    "chidori-20270105T190000Z-catalog-v1--labels-and-keywords.sqlite",
    "chidori-20270105T190000Z-catalog-v1--5-labels-and-keywords.sqlite",
    "chidori-20270105T190000Z-catalog-v1-05-labels-and-keywords.sqlite",
    "chidori-20270105T190000Z-catalog-v1-5-labels-and-keywords copy.sqlite",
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

/// One backup a day, each with so many labels and keywords. Nil stands for one from before the
/// names said it.
struct BackupHistory: Sendable {
    let counts: [Int?]
    /// The days whose backups stay besides the five newest.
    let stay: [Int]

    init(_ counts: [(count: Int?, days: Int)], stay: [Int] = []) {
        self.counts = counts.flatMap { Array(repeating: $0.count, count: $0.days) }
        self.stay = stay
    }

    /// 12 percent fewer each day, which never looks like much.
    static let slowLoss = BackupHistory(
        [(10_000, 5)] + (1...30).map { (Int(10_000 * pow(0.88, Double($0))), 1) }, stay: [4])
}

@Test(arguments: [
    // After several clean-ups, only one is left, not one for each.
    BackupHistory([(80_000, 6), (30_000, 10), (12_000, 10), (5_000, 10)], stay: [5]),
    .slowLoss,
    BackupHistory([(100, 5), (0, 15)], stay: [4]),
    BackupHistory([(100, 5), (99, 15)], stay: [4]),
    BackupHistory([(1, 5), (0, 15)], stay: [4]),
    BackupHistory([(100, 5), (0, 5), (100, 5)]),
    BackupHistory([(100, 5), (101, 15)]),
    BackupHistory([(0, 15)]),
    BackupHistory([(nil, 5), (0, 1), (1, 5)], stay: [4]),
    BackupHistory([(nil, 5), (1_000_000, 15)], stay: [4]),
    BackupHistory([(nil, 5), (100, 5), (50, 15)], stay: [4, 9]),
])
func theBackupWithTheMostLabelsAndKeywordsStays(history: BackupHistory) {
    let all = history.counts.enumerated().map { backup(Double($0.offset), count: $0.element) }
    var kept: [CatalogBackupName] = []
    for new in all {
        let removed = CatalogBackupName.outdated(among: kept, after: new)
        kept = (kept + [new]).filter { !removed.contains($0) }
    }
    #expect(Set(kept) == Set(history.stay.map { all[$0] } + all.suffix(5)))
}

/// The clock was set back to between two of them. Nobody knows what is in either, but the later
/// one is more likely to have everything.
@Test func aClockSetBackDoesNotChangeWhichUncountedBackupStays() {
    let newest = backup(10, count: nil)
    var kept = [backup(0, count: nil), newest]
    for hour in 1...6 {
        let new = backup(5 + Double(hour) / 24)
        let removed = CatalogBackupName.outdated(among: kept, after: new)
        kept = (kept + [new]).filter { !removed.contains($0) }
    }
    #expect(kept.filter { !(5...6).contains($0.time.timeIntervalSince(january5) / day) } == [newest])
}

/// Labels come and go, the catalog is replaced and restored, and the clock is set to another time.
@Test(arguments: UInt64(0)..<100)
func noChanceOfEventsLosesTheBackupWithTheMost(seed: UInt64) {
    var random = SplitMix64(seed: seed)
    var kept = (0..<Int.random(in: 0...6, using: &random)).map { backup(Double($0), count: nil) }
    let lastUncounted = kept.last
    var counts: [CatalogBackupName: Int] = [:]
    var (time, count, most) = (january5 + 6 * day, 0, 0)
    for _ in 0..<200 {
        time += Bool.random(using: &random) || Bool.random(using: &random)
            ? day : day * Double.random(in: -300...300, using: &random)
        count = switch Int.random(in: 0..<8, using: &random) {
        case 0: 0
        case 1: count / 2
        case 2: most
        case 3, 4: count * 88 / 100
        default: count + Int.random(in: 0...1_000, using: &random)
        }
        most = max(most, count)
        let new = CatalogBackupName(time: time, catalogNumber: 1, annotationCount: count, notUsedIn: kept)
        counts[new] = count
        let removed = CatalogBackupName.outdated(among: kept, after: new)
        kept = (kept + [new]).filter { !removed.contains($0) }

        #expect(kept.contains(new))
        #expect(kept.contains { counts[$0] == most })
        #expect(lastUncounted.map(kept.contains) ?? true)
        #expect(kept.count <= (lastUncounted == nil ? 6 : 7))
    }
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
