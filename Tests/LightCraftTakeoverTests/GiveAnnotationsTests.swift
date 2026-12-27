// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

@Suite struct GiveAnnotationsTests {
    // MARK: - Keywords

    @Test func theKeywordTreeIsTheSameAsInLightCraft() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["Places|Italy|Rome|Forum", "places|ITALY", "Family|Rome"])
        test.add("library/gone.jpg", keywords: ["Cafe"])
        test.listed = ["Archive|2019", "Caf\u{E9}"]
        let run = try test.run()
        #expect(try run.keywords() == [
            "Places", "Places|Italy", "Places|Italy|Rome", "Places|Italy|Rome|Forum", "Family", "Family|Rome",
            "Archive", "Archive|2019", "Cafe", "Caf\u{E9}",
        ])
        #expect(try run.annotations()[item]?.keywords == ["Places|Italy|Rome|Forum", "Places|Italy", "Family|Rome"])
        #expect(run.report.keywords.map(\.state).allSatisfy { $0 == .new })
        let forum = run.report.keywords.first { $0.path.last == "Forum" }
        #expect(forum?.photos == 1 && forum?.given == 1)
        let cafe = run.report.keywords.first { $0.path == ["Cafe"] }
        #expect(cafe?.photos == 1 && cafe?.given == 0)
    }

    @Test func keywordsOfChidoriStayAndAreReported() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg", keywords: [["Trips", "Rome"], ["Family"]])
        test.add("library/1.jpg", keywords: ["Rome", "family", "Places"])
        let run = try test.run()
        #expect(try run.annotations()[item]?.keywords == ["Trips|Rome", "Family", "Rome", "Places"])
        let keywords = Dictionary(uniqueKeysWithValues: run.report.keywords.map { ($0.path.joined(), $0) })
        #expect(keywords["family"]?.state == .existing && keywords["family"]?.chidoriPath == ["Family"])
        #expect(keywords["family"]?.given == 0 && keywords["family"]?.alreadyThere == 1)
        #expect(keywords["Rome"]?.nameIsElsewhere == true && keywords["Places"]?.nameIsElsewhere == false)
    }

    @Test func namesThatChidoriCannotHaveStopTheRunBeforeAnythingIsWritten() throws {
        let test = try TestTakeover()
        try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["People|Smith, John", "Two  spaces", "Cafe\u{301}", "Fine"])
        // LightCraft tells these apart, chidori doesn't.
        test.listed = ["Street|Ros\u{E9}", "Street|Ros\u{E9}\u{200B}", "\u{200B}", "a > b"]
        let before = try Data(contentsOf: test.catalog)
        guard case .keywordNames(let problems) = refusal({ try test.run() }) else {
            Issue.record("The run wasn't stopped.")
            return
        }
        let reasons = Dictionary(grouping: problems, by: { $0.path.joined(separator: "|") }).mapValues { $0.map(\.reason) }
        #expect(reasons == [
            "People|Smith, John": [.refused(.forbiddenCharacter(","))], "Two  spaces": [.changed(to: "Two spaces")],
            "Cafe\u{301}": [.changed(to: "Caf\u{E9}")], "\u{200B}": [.refused(.emptyName)],
            "a > b": [.refused(.forbiddenCharacter(">"))],
            "Street|Ros\u{E9}\u{200B}": [.changed(to: "Ros\u{E9}"), .sameAs(["Street", "Ros\u{E9}"])],
        ])
        #expect(test.runFolders.isEmpty)
        #expect(try Data(contentsOf: test.catalog) == before)
        let list = try String(contentsOf: test.folder.appending(path: "keywords-to-rename.txt"), encoding: .utf8)
        #expect(list.split(separator: "\n").count == problems.count)
        #expect(list.contains("People|Smith, John: a keyword can't have “,” in chidori"))
        #expect(list.contains("Ros\u{E9}\\u{200B}"))
    }

    @Test func keywordsInTheFileAreLeftOutWithAllInsideThem() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["Places|Italy|Rome", "Places", "People|Smith, John", "#1"])
        try test.leaveOut("places|italy\r\n\nPeople|Smith, John\n")
        let run = try test.run()
        #expect(try run.keywords() == ["Places", "People", "#1"])
        #expect(try run.annotations()[item]?.keywords == ["Places", "#1"])
        let leftOut = run.report.keywords.filter { $0.state == .leftOut }
        #expect(Set(leftOut.map { $0.path.joined(separator: "|") }) == ["Places|Italy", "Places|Italy|Rome", "People|Smith, John"])
        #expect(leftOut.reduce(0) { $0 + $1.skipped } == 2)

        // As the list of the names to change writes what nobody can see.
        test.photos[0].keywords.append("Ro\u{200B}me")
        try test.leaveOut("places|italy\nPeople|Smith, John\nRo\\u{200B}me")
        #expect(try test.run().keywords() == ["Places", "People", "#1"])

        try test.leaveOut("Places|Itly\nPlaces")
        #expect(refusal { try test.run() } == .unknownKeywordsToLeaveOut(["Places|Itly"]))
    }

    // MARK: - Labels and rejections

    @Test func whatChidoriHasIsNeverReplaced() throws {
        let test = try TestTakeover()
        let green = try test.addItem("library/green.jpg", label: .green)
        let red = try test.addItem("library/red.jpg", label: .red, rating: -1)
        let stars = try test.addItem("library/stars.jpg", rating: 4)
        for name in ["green", "red", "stars"] { test.add("library/\(name).jpg", label: .red, flag: .reject) }
        let run = try test.run()
        #expect(try run.annotations() == [
            green: .init(label: .green, rating: -1), red: .init(label: .red, rating: -1), stars: .init(label: .red, rating: 4),
        ])
        #expect(run.report.labels == .init(given: 1, alreadyThere: 1))
        #expect(run.report.rejections == .init(given: 1, alreadyThere: 1))
        #expect(run.report.conflicts == [
            .init(itemID: green, path: "library/green.jpg", kind: .otherLabel(lightCraft: .red, chidori: .green)),
            .init(itemID: stars, path: "library/stars.jpg", kind: .stars(4)),
        ])
    }

    @Test func severalRecordsOfOneFile() throws {
        let test = try TestTakeover()
        let items = try (1...6).map { try test.addItem("library/\($0).jpg") }
        // Only the original's label and rejection count, but the keywords of both.
        let original = test.add("library/1.jpg", keywords: ["Rome"], label: .red)
        test.add("library/1.jpg", keywords: ["Paris"], label: .blue, flag: .reject, copyOf: original)
        // A label that only a copy has.
        let plain = test.add("library/2.jpg")
        test.add("library/2.jpg", label: .blue, flag: .reject, copyOf: plain)
        // Two labels, and one that is only on one of them. He may have removed it on the other.
        test.add("library/3.jpg", label: .red, flag: .reject)
        test.add("library/3.JPG", label: .blue, flag: .reject)
        test.add("library/4.jpg", label: .red)
        test.add("library/4.JPG", keywords: ["Rome"], isDeleted: true)
        // Not rejected everywhere.
        test.add("library/5.jpg", flag: .reject, isDeleted: true)
        test.add("library/5.JPG")
        // Browsed and deleted photos are like others.
        test.add("library/6.jpg", label: .green, isDeleted: true, isBrowsed: true)
        let run = try test.run()
        let expected: [Annotations] = [
            .init(label: .red, keywords: ["Rome", "Paris"]), .init(), .init(rating: -1), .init(keywords: ["Rome"]),
            .init(), .init(label: .green),
        ]
        #expect(try run.annotations() == Dictionary(uniqueKeysWithValues: zip(items, expected)))
        #expect(run.report.conflicts.map(\.kind) == [
            .labelsOfSeveralRecords([.blue, .red], isMissingOnOne: false), .labelsOfSeveralRecords([.red], isMissingOnOne: true),
            .notRejectedInAllRecords,
        ])
        // The label and the rejection of the second photo, and the rejection of the first.
        #expect(run.report.onlyOnCopies == 3)
        #expect(run.report.copies == 2 && run.report.deleted == 3 && run.report.browsed == 1)
    }

    @Test func aFileThatChidoriCannotShowGetsOnlyALabel() throws {
        let test = try TestTakeover()
        let raw = try test.addItem("library/1.cr2", kind: .unsupported)
        let video = try test.addItem("library/2.mov", kind: .video)
        for name in ["1.cr2", "2.mov"] { test.add("library/\(name)", keywords: ["Rome"], label: .red, flag: .reject) }
        let run = try test.run()
        #expect(try run.annotations() == [raw: .init(label: .red), video: .init(label: .red, rating: -1, keywords: ["Rome"])])
        #expect(run.report.unsupportedWithKeywords == 1 && run.report.unsupportedRejected == 1)
    }

    @Test func namesOfLabelsAreGivenOnlyToThoseWithoutOne() throws {
        let test = try TestTakeover()
        _ = try test.open().setLabelName(LabelName("Mine"), for: .green)
        test.labelNames = [
            .red: "To print", .yellow: "Blue", .green: "Theirs", .blue: String(repeating: "x", count: 51), .purple: "to PRINT",
        ]
        let run = try test.run()
        let names = try CatalogDatabase(path: run.after.path).labelNames()
        #expect(Label.allCases.map { names[$0]?.text } == ["To print", nil, "Mine", nil, nil])
        #expect(run.report.labelNames.map(\.result) == [
            .given("To print"), .taken(by: .blue), .alreadyThere("Mine"), .tooLong, .taken(by: .red),
        ])
    }

    // MARK: - The report

    /// He chooses from this list what to leave out.
    @Test func theReportListsEveryKeywordBelowTheOneThatItIsIn() throws {
        let test = try TestTakeover()
        test.listed = (1...1_100).map { "Numbers|\($0)" } + ["zoo", "Animals", "Numbers 2"]
        let text = try test.run().report.text
        let list = text.split(separator: "\n").filter { $0.hasSuffix(" — 0, new") }.map { $0.dropFirst(2).dropLast(9) }
        #expect(list.count == 1_104)
        #expect(list.prefix(3) == ["Animals", "Numbers", "Numbers|1"] && list.suffix(2) == ["Numbers 2", "zoo"])
    }

    @Test func theReportCountsWhatIsNotTakenAndWhatComesAfterwards() throws {
        let test = try TestTakeover()
        let ids = try (1...4).map { try test.addItem("library/\($0).jpg") }
        try test.addItem("library/5.jpg", keywords: [["Mine"]])
        for number in 1...3 { test.add("library/\(number).jpg", keywords: ["Rome"], flag: number == 1 ? .pick : .none, rating: number - 1) }
        test.add("library/4.jpg", rating: 5)
        test.listed = ["People|Anna", "People|Ben", "People"]
        test.persons = ["People|Anna", "People|Ben"]
        try test.change { db in
            // The first two are twins, and the third has its fingerprint already.
            try db.execute(sql: "UPDATE media_items SET modified_at = 1000 WHERE id IN (?, ?)", arguments: [ids[0], ids[1]])
            try db.execute(sql: "UPDATE media_items SET quick_hash = randomblob(32) WHERE id = ?", arguments: [ids[2]])
        }
        let run = try test.run()
        let report = run.report
        #expect(report.photos == 4 && report.starred == 3 && report.picked == 1 && report.keywordsForPersons == 2)
        #expect(report.withTwin == 2 && report.withoutFingerprint == 3)
        #expect(abs(report.hoursOfReading - 3 * 0.041 / 3_600) < 0.000_001)
        #expect(report[.found] == .init(all: 4, withSomething: 3))
        #expect(try run.annotations()[ids[3]] == Annotations())
        let text = try String(contentsOf: run.folder.appending(path: "report.txt"), encoding: .utf8)
        #expect(text == report.text)
        #expect(text.contains("3 photos with stars") && text.contains("Rome — 3, new") && text.contains("2 keywords that are marked as persons"))
        // The next run refuses the catalog if he only puts one of the two in place.
        #expect(text.contains("put after.sqlite in the place") && text.contains("delete that taken.sqlite"))

        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: run.folder.appending(path: "report.json")))
        #expect((json as? [String: Any])?["starred"] as? Int == 3)
        let photos = try DatabaseQueue(path: run.folder.appending(path: "photos.sqlite").path)
        #expect(try photos.read { try Int64.fetchAll($0, sql: "SELECT item_id FROM photos WHERE result = 'found' ORDER BY photo_id") } == ids)
    }
}
