// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import Foundation
import Testing
@testable import LightCraftTakeover

/// Whatever stops the takeover, the maintainer reads what is wrong and what to do, not the name of a case.
@Suite struct ExplanationTests {
    private static let library: [LibraryRefusal] = [
        .notALibrary, .noLockFile, .isOpen, .notAFile("catalog.snap"), .failed("clone", errno: ENOSPC), .copyExists, .copyInsideLibrary,
        .unfinishedMoves(2), .unreadable(file: "catalog.snap", byte: 7), .unknownFormat(file: "catalog.snap", "x"),
        .unsupportedVersion(file: "catalog.snap", 16), .unknownKey(file: "catalog.snap", "x"), .repeatedKey(file: "catalog.snap", "x"),
        .missingKey(file: "catalog.snap", "x"), .photosInBothPlaces, .invalidSegmentList("1.json"), .damagedSegment("1.json", .missing),
        .damagedSegment("1.json", .size), .damagedSegment("1.json", .checksum), .damagedSegment("1.json", .photoCount), .damagedSegment("1.json", .idRange),
        .wrongPhotoCount(expected: 2, found: 1), .unreadableLogLine(3), .missingChange(beforeLine: 3), .impossibleChange(line: 3), .wrongID(.photo, 1),
        .unorderedID(.album, 1), .usedNextID(.stack), .invalidParent(album: 1), .albumInsideItself(1), .unknownValue(field: "flag", "x"),
    ]
    private static let takeover: [TakeoverRefusal] = [
        .programsOpen(["chidori", "LightCraft"]), .catalogOpen, .notACatalog, .otherCatalogNumber(1, expected: 2), .otherCatalogNumber(3, expected: 2),
        .catalogDamaged, .catalogWithoutLogs, .noRootFolder, .invalidMountPoint("photos"), .anotherRun, .runsBesideTheCatalog, .unknownKeywordsToLeaveOut(["x"]),
        .keywordNames([]), .takenIsMissing, .notTheCatalogOfTheLastRun, .interruptedMove("place", run: "run-1"),
    ]
    private static let swap: [SwapRefusal] = [
        .programsOpen(["chidori"]), .notARun, .notChecked, .checkFailed, .changedSinceTheCheck("after.sqlite"), .catalogChanged, .alreadyInPlace,
        .notInPlace, .anotherRunInPlace, .noBackup(folder: "/x"), .oldBackup("x", hours: 30), .interruptedForAnotherCatalog("/x"), .folderIsGone("/x"),
        .unfinished(.init(command: "place", run: "run-1", catalog: "/x", isMoved: true, other: nil, why: "No space.")),
    ]
    private static let others: [any Error] = [
        CatalogError.unknownMigrations, POSIXError(.ENOSPC), CocoaError(.fileReadNoSuchFile), DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "")),
    ]

    @Test func eachErrorSaysWhatIsWrongAndWhatToDo() {
        let errors: [any Error] = Self.library + Self.takeover + Self.swap + Self.others
        for error in errors {
            let text = explanation(of: error)
            let name = String(String(describing: error).prefix { $0 != "(" })
            #expect(!text.contains(name), "\(text)")
            #expect(text.replacing(/LightCraft|macOS/, with: "").firstMatch(of: /[a-z][A-Z]/) == nil, "\(text)")
            #expect(text.contains(/\b(Quit|Name|Open|Delete|Connect|Choose|Look|Start|start|Make|make|Take|Put|Do|Read|Let|Copy|Use|Install|Wait|Write|Rename|Somebody has to)\b/), "\(text)")
        }
    }

    /// The numbers and names in it are what he needs.
    @Test func anExplanationHasTheDetails() {
        #expect(explanation(of: LibraryRefusal.failed("clone", errno: ENOSPC)).contains("No space left on device"))
        #expect(explanation(of: LibraryRefusal.unreadableLogLine(3)).contains("Line 3"))
        #expect(explanation(of: TakeoverRefusal.unknownKeywordsToLeaveOut(["Rome\u{200B}"])).contains("Rome\\u{200B}"))
        #expect(explanation(of: TakeoverRefusal.interruptedMove("back", run: "run-2")).contains("just take-over back CATALOG FOLDER/run-2"))
        // `place` doesn't start without it.
        #expect(explanation(of: TakeoverRefusal.interruptedMove("place", run: "run-2")).contains("just take-over place CATALOG FOLDER/run-2 --backups"))
        #expect(explanation(of: SwapRefusal.oldBackup("chidori-1", hours: 30)).contains("chidori-1, is 30 hours old"))
    }
}
