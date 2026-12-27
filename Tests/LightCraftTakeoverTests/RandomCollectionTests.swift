// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import Testing
@testable import LightCraftTakeover

/// Made-up photos and random rules in LightCraft's own form. For each collection, `SimpleRules` below
/// says which photos LightCraft shows. It is written from LightCraft's source (`Rule::matches` in
/// `rules.rs`, `Filter::matches_in` in `query.rs`, at c425fc976a) and shares nothing with the program.
///
/// The two libraries differ in every way that the report knows, but for moved photos. A collection has
/// to find the same photos as there, among those that both programs have, or the report has to say
/// exactly how many are different and why. Only photos that differ themselves may be. The evaluation
/// also knows which rules have to be refused.
@Suite struct RandomCollectionTests {
    /// As LightCraft writes them. To chidori, the fifth and sixth have the same kind of accent.
    private static let folders = [
        "", "Winter/", "Winter/Day 1/", "Winter 2/", "Caf\u{E9}/", "Cafe\u{301} 2/", "Winter/2019/", "Hauptstra\u{DF}e/", "\u{39F}\u{394}\u{39F}\u{3A3}/",
    ]
    private static let keywords = [
        "Places|Italy|Rome", "Places|Italy", "Places", "Italy", "Family|Rome", "Family|\u{39F}\u{394}\u{39F}\u{3A3}", "Italian food", "Caf\u{E9}",
        // They only continue the names of others.
        "Placesmore", "Places|Italymore",
    ]
    private static let times = [
        "2018-12-31T23:59:59", "2019-01-01T00:00:00", "2019-07-14T15:21:07", "2019-07-14T15:21:08", "2019-07-31T23:59:59",
        "2019-08-01T00:00:00", "2019-12-31T23:59:59", "2020-02-29T12:00:00", "2020-03-01T00:00:00",
    ]

    private typealias Reason = TakeoverReport.Collection.Difference.Reason

    private struct Counts {
        /// Collections that were taken, and those of them with some of the shared photos but not all.
        var taken = 0, some = 0
        var differing = 0, refusedForText = 0, refusedForMountPoint = 0
        var reasons: Set<Reason> = []

        mutating func add(_ other: Counts) {
            taken += other.taken
            some += other.some
            differing += other.differing
            refusedForText += other.refusedForText
            refusedForMountPoint += other.refusedForMountPoint
            reasons.formUnion(other.reasons)
        }
    }

    /// All in one test, so that it can show that it isn't about nothing.
    @Test func aCollectionFindsTheSamePhotosAsInLightCraftOrTheReportSaysWhyNot() async throws {
        var all = Counts()
        try await withThrowingTaskGroup(of: Counts.self) { group in
            for seed in 1...100 as ClosedRange<UInt64> {
                if seed > 6, let counts = try await group.next() { all.add(counts) }
                group.addTask { try await check(seed) }
            }
            for try await counts in group { all.add(counts) }
        }
        #expect(all.taken > 600 && all.some > 500 && all.differing > 200 && all.taken - all.differing > 250, "\(all)")
        #expect(all.refusedForText > 10 && all.refusedForMountPoint > 5, "\(all)")
        #expect(all.reasons == Set(Reason.allCases).subtracting([.moved, .otherRules, .wrongTranslation]), "\(all)")
    }

    private func check(_ seed: UInt64) async throws -> Counts {
        var random = SplitMix64(seed: seed)
        func chance(_ one: Int, in all: Int) -> Bool { Int.random(in: 0..<all, using: &random) < one }
        // In some libraries, chidori knows the same about each photo. Then nothing may differ.
        let isSame = chance(1, in: 3)
        func differs(_ one: Int, in all: Int) -> Bool { !isSame && chance(one, in: all) }
        let test = try TestTakeover()
        test.mountPoints = ["/Volumes/photos", "/Volumes/photos-1"]
        for name in ["To Print", "Red", "None", "blue"] where chance(1, in: 2) {
            guard let label = Label.allCases.randomElement(using: &random), label.rawValue != name.lowercased() else { continue }
            test.labelNames[label] = name
        }
        test.listed = Self.keywords
        let leftOut = differs(1, in: 2) ? Self.keywords.randomElement(using: &random) : nil
        for folder in Self.folders.dropFirst() { try test.addFolder("library/" + folder.dropLast()) }

        /// Why a photo in chidori can be another one to a rule.
        var reasons: [Int64: Set<Reason>] = [:]
        var itemOf: [UInt64: Int64] = [:]
        // Some folders have only photos by one of the mount points.
        let volumes = Self.folders.map { _ in [["photos"], ["photos"], ["photos-1"], ["photos", "photos-1"]].randomElement(using: &random) ?? [] }
        for number in 1...40 {
            let folder = Int.random(in: 0..<Self.folders.count, using: &random)
            let path = "library/\(Self.folders[folder])\(["IMG", "winter", "Rome"].randomElement(using: &random) ?? "")\(number).JPG"
            let captured = chance(3, in: 4) ? Self.times.randomElement(using: &random) : nil
            // LightCraft keeps parts of a second and the time zone, if the camera had them.
            let rest = ["", "", ".250", "+02:00", "Z"].randomElement(using: &random) ?? ""
            let isHidden = differs(1, in: 14), rating = Int.random(in: 0...5, using: &random)
            var own = Array(Self.keywords.shuffled(using: &random).prefix(Int.random(in: 0...2, using: &random)))
            // Another way to write the same keyword, which LightCraft's rules don't take for the same.
            let hasSpaces = differs(1, in: 10) && own.contains { $0.contains("|") }
            if hasSpaces { own = own.map { $0.replacingOccurrences(of: "|", with: " | ") } }
            let volume = volumes[folder].randomElement(using: &random) ?? ""
            func add(_ label: Label?, _ flag: LightCraftPhoto.Flag, copyOf: UInt64? = nil) -> UInt64 {
                test.add(
                    "/Volumes/\(volume)/\(path)", captured: captured.map { $0 + rest }, keywords: own, label: label, flag: flag,
                    rating: rating, isDeleted: isHidden, copyOf: copyOf)
            }
            let label = chance(2, in: 3) ? Label.allCases.randomElement(using: &random) : nil
            var ids = [add(label, [.none, .reject, .pick].randomElement(using: &random) ?? .none)]
            // Some are only in LightCraft.
            guard number % 7 > 0 else { continue }
            var why: Set<Reason> = isHidden ? [.hidden] : []
            if differs(1, in: 16) {
                ids.append(add(Label.allCases.randomElement(using: &random), .none, copyOf: ids[0]))
                why.formUnion([.severalRecords, .otherLabel, .otherRejection])
            }
            if hasSpaces { why.insert(.mergedKeywords) }
            if let leftOut, own.map({ $0.replacingOccurrences(of: " | ", with: "|") }).contains(where: { $0 == leftOut || $0.hasPrefix(leftOut + "|") }) { why.insert(.keywordLeftOut) }
            let isUnsupported = differs(1, in: 14)
            if isUnsupported { why.insert(.unsupported) }
            var inChidori = captured, given: Label?, stars = 0
            if captured != nil, differs(1, in: 14) {
                inChidori = chance(1, in: 2) ? nil : Self.times.randomElement(using: &random)
                why.insert(inChidori == nil ? .fileDate : .otherDate)
            }
            if differs(1, in: 20) {
                (given, stars) = (.purple, isUnsupported ? 0 : 3)
                why.formUnion([.otherLabel, .otherRejection])
            }
            let item = try test.addItem(
                path.precomposedStringWithCanonicalMapping, captured: inChidori, kind: isUnsupported ? .unsupported : .photo, label: given, rating: stars)
            if !isUnsupported, differs(1, in: 10) {
                // The first and the last are only in chidori, inside of others.
                try test.give(item, [["Places", "Tokyo"], ["Places"], ["Italy", "Oslo"]].randomElement(using: &random).map { [$0] } ?? [])
                why.insert(.otherKeywords)
            }
            for id in ids { itemOf[id] = item }
            reasons[item] = why
        }
        // And one is only in chidori.
        try test.addItem("library/Winter/only here.jpg", label: .red)
        if let leftOut { try test.leaveOut(leftOut) }

        let lightCraft = SimpleRules(test, leftOut: leftOut)
        var maker = RuleMaker(random: random, lightCraft: lightCraft)
        for _ in 0..<16 {
            maker.mayBeUnknown = Int.random(in: 0..<4, using: &maker.random) == 0
            let hasRules = Int.random(in: 0..<6, using: &maker.random) > 0
            let filter = maker.filter(isNeeded: !hasRules)
            test.addSmartAlbum(match: maker.match(), hasRules ? maker.rules(depth: 0) : nil, filter: filter)
            maker.albums = test.albums
        }
        // Those that are used aren't always the ones with lower IDs. They still come first here.
        let order = Array(test.albums.indices).shuffled(using: &maker.random)
        // No collection has the number 99.
        test.renumberAlbums { $0 > 16 ? $0 : UInt64(order[Int($0) - 1] + 1) }

        let run = try test.run()
        #expect(run.report.collections.count == 16 && run.report.comparedPhotos == reasons.count)
        // Works out those rules once more that it knows, and says which it doesn't.
        let answer = try test.check(run)
        #expect(answer.passed, "seed \(seed): \(answer.text)")
        var known = lightCraft, counts = Counts()
        for album in test.albums {
            let collection = try run.collection(album.id)
            let filter = try #require(album.filter)
            let name = "seed \(seed), album \(album.id), \(filter.filter { !($0.value is NSNull) })"
            guard known.isKnown(filter) else {
                #expect(collection.state == .refused, "\(name)")
                if collection.reasons.contains(where: { if case .severalMountPoints = $0 { true } else { false } }) { counts.refusedForMountPoint += 1 }
                continue
            }
            if case .findsOthers = collection.reasons.first {
                // Only for text that the two compare in another way. Those that use it are refused too.
                #expect(known.hasTextOfItsOwn(filter), "\(name): \(collection.reasons)")
                counts.refusedForText += 1
                continue
            }
            #expect(collection.state == .new, "\(name): \(collection.reasons)")
            guard let id = collection.id else { continue }
            let expected = Set(known.photos(in: album.id, filter, among: test.photos).compactMap { itemOf[$0] })
            let found = try await run.items(in: id).intersection(reasons.keys)
            #expect(collection.comparedPhotos == found.union(expected).count, "\(name)")
            // chidori knows all folders, and every seventh photo isn't in them.
            let missing = known.photos(in: album.id, filter, among: test.photos).filter { itemOf[$0] == nil }
            #expect(collection.uncompared == (missing.isEmpty ? [] : [.init(reason: .gone, count: missing.count)]), "\(name)")
            let differences = collection.differences
            #expect(differences.reduce(0) { $0 + $1.more } == found.subtracting(expected).count, "\(name)")
            #expect(differences.reduce(0) { $0 + $1.fewer } == expected.subtracting(found).count, "\(name)")
            // Each has a reason, and there is none that no photo has.
            let differing = found.symmetricDifference(expected).map { reasons[$0] ?? [] }
            #expect(!differing.contains([]), "\(name): \(differences)")
            #expect(Set(differences.map(\.reason)).isSubset(of: differing.reduce([]) { $0.union($1) }), "\(name): \(differences)")

            counts.taken += 1
            if !found.isEmpty, found.count < reasons.count { counts.some += 1 }
            if !differences.isEmpty { counts.differing += 1 }
            counts.reasons.formUnion(differences.map(\.reason))
        }
        return counts
    }
}

private extension TestTakeover {
    func renumberAlbums(_ new: (UInt64) -> UInt64) {
        func changed(_ json: Any) -> Any {
            if let list = json as? [Any] { return list.map(changed) }
            guard var object = json as? [String: Any] else { return json }
            if object["field"] as? String == "album" {
                if let id = object["value"] as? Int { object["value"] = Int(new(UInt64(id))) }
                if let id = (object["value"] as? String).flatMap(UInt64.init) { object["value"] = "\(new(id))" }
            }
            if let id = object["album"] as? Int { object["album"] = Int(new(UInt64(id))) }
            return object.mapValues(changed)
        }
        albums = albums.map { album in
            MadeUpAlbum(id: new(album.id), name: album.name, filter: album.filter.map { changed($0) as? [String: Any] ?? [:] })
        }
    }
}

/// Makes rules as LightCraft's editor and its older versions have stored them.
private struct RuleMaker {
    var random: SplitMix64
    let lightCraft: SimpleRules
    var albums: [MadeUpAlbum] = []
    /// Whether some rules can be ones that have to be refused.
    var mayBeUnknown = false

    mutating func match() -> String { pick(["all", "any", "none"]) }

    private mutating func pick<Value>(_ values: [Value]) -> Value { values[Int.random(in: 0..<values.count, using: &random)] }
    private mutating func isRare() -> Bool { mayBeUnknown && Int.random(in: 0..<4, using: &random) == 0 }

    mutating func rules(depth: Int) -> [[String: Any]] {
        if isRare(), isRare() { return [] }
        return (0..<Int.random(in: 1...3, using: &random)).map { _ in
            depth < 3 && Int.random(in: 0..<4, using: &random) == 0 ? group(match(), rules(depth: depth + 1)) : known()
        }
    }

    /// Tries until the rule is one that chidori has, unless it may be another one.
    private mutating func known() -> [String: Any] {
        while true {
            let rule = any()
            if mayBeUnknown || lightCraft.isKnown(rule: rule) { return rule }
        }
    }

    private mutating func any() -> [String: Any] {
        if isRare() { return pick([rule("rating", "gte", 3), rule("text", "contains", "rome"), rule("fileName", "contains", "img"), rule("edited", "is", true)]) }
        switch Int.random(in: 0..<(albums.isEmpty ? 7 : 9), using: &random) {
        case 0:
            return rule("label", pick(isRare() ? ["contains"] : ["is", "isNot"]), pick(["red", " Yellow", "green", "BLUE", "purple", "none", "to print", "pink"]))
        case 1: return rule("flag", pick(["is", "isNot"]), pick(["reject", "Rejected", "reject", "pick"]))
        case 2: return rule("truncated", "is", pick([true, false]))
        case 3:
            return rule(
                "keywords", pick(["contains", "notContains", "is", "startsWith", "isEmpty", "isNotEmpty"]),
                pick(["ROME", "ital", "rome places", "Italy", "Places|Italy", "places|italy|rome", "Fam", "caf\u{E9}", "\u{3BF}\u{3B4}\u{3BF}\u{3C2}", "Paris", "food", "tokyo"]))
        case 4:
            return rule("filePath", pick(["contains", "notContains"]), pick([
                "winter", "/Winter/", "Day 1", " img ", ".jpg", "/rome", "winter/2019/", "WINTER\\Day", "CAF\u{C9}", "2019", "nowhere", "library", "/",
                "photos/library/Winter/", "/Volumes/photos/library/Winter/", "/volumes/photos/LIBRARY/winter/day 1/", "/Volumes/photos/library/Winter",
                "/Volumes/photos/library/Summer/", "/Volumes/photos-1/library/Winter/", "/Volumes/photos-1/library/Winter 2/", "/Volumes/photos/library/Winter 2/",
                "/Volumes/photos/library/Hauptstra\u{DF}e/", "stra\u{DF}e", "strasse", "cafe\u{301}", "\u{3BF}\u{3B4}\u{3BF}\u{3C3}", "/\u{3BF}\u{3B4}\u{3BF}\u{3C2}/",
            ]))
        case 5:
            func date(_ self: inout RuleMaker) -> String {
                self.pick([
                    "2018", "2019", "2020", "2019-07", "2020-02", "2019-07-14", "2019-12-31", "2020-02-29", "2019-07-14T15", "2019-07-14 15:21",
                    "2019-07-14T15:21:07", "2019-08-01T00:00:00", " 2019 ", "2019-02-29",
                ])
            }
            let op = pick(["is", "after", "before", "between", "between"])
            return rule("captureDate", op, op == "between" ? [date(&self), date(&self)] : date(&self))
        case 6:
            let op = pick(["is", "isNot", "gte", "lte", "gt", "lt", "between"]), numbers: [Any] = [0, 0, 1, 1, 2, 0.5, "0", " 1"]
            return rule("keywordCount", op, op == "between" ? [pick(numbers), pick(numbers)] : pick(numbers))
        default:
            // The number can be one that it was given as text.
            let id = Int(pick(albums).id)
            return rule("album", pick(["is", "is", "isNot", "isNot", "lt"]), pick([id, id, "\(id)", 99]))
        }
    }

    mutating func filter(isNeeded: Bool) -> [String: Any] {
        guard isNeeded || Int.random(in: 0..<4, using: &random) == 0 else { return [:] }
        var filter: [String: Any] = [:]
        switch Int.random(in: 0..<(albums.isEmpty ? 4 : 5), using: &random) {
        case 0: filter["flag"] = "reject"
        case 1: filter["label"] = pick(["red", "blue"])
        case 2: filter["labels"] = pick([["red"], ["green", "yellow", "purple"]])
        case 3: filter["keyword"] = pick(["places", "Places|ITALY", "family|\u{3BF}\u{3B4}\u{3BF}\u{3C2}"])
        default: filter["album"] = Int(pick(albums).id)
        }
        if isRare() { filter.merge(pick([["rating": 2], ["kind": "image"], ["text": "rome"], ["flags": ["reject"]]])) { $1 } }
        return filter
    }
}

/// LightCraft's rules once more, in the simplest way: each question about each photo.
private struct SimpleRules {
    private let labelNames: [Label: String]
    /// Every keyword in lower case, also those that only have others inside them.
    private let tree: Set<String>
    /// The photos of each collection that chidori has to have.
    private var found: [Int: Set<UInt64>] = [:]
    /// In lower case, of all photos, whether chidori has them or not.
    private let paths: [String]
    private let leftOut: String?

    init(_ test: TestTakeover, leftOut: String?) {
        labelNames = test.labelNames.mapValues { $0.lowercased() }
        paths = test.photos.map { Self.lower($0.path) }
        self.leftOut = leftOut.map(Self.lower)
        tree = Set((test.listed + test.photos.flatMap(\.keywords)).flatMap { keyword in
            let levels = keyword.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            return levels.indices.map { Self.lower(levels[...$0].joined(separator: "|")) }
        })
    }

    /// Rust's lower case: a capital sigma is another letter after a letter and before none.
    private static func lower(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        return scalars.indices.map { index in
            let isLast = scalars[index] == "\u{3A3}" && index > 0 && scalars[index - 1].properties.isAlphabetic
                && (index + 1 == scalars.count || !scalars[index + 1].properties.isAlphabetic)
            return isLast ? "\u{3C2}" : scalars[index].properties.lowercaseMapping
        }.joined()
    }

    /// By scalars. To `String.contains`, it doesn't matter how an accent is stored.
    private static func has(_ text: String, _ part: String) -> Bool {
        let text = Array(text.unicodeScalars), part = Array(part.unicodeScalars)
        return text.indices.contains { text[$0...].starts(with: part) }
    }

    private static func want(_ value: Any?) -> String { lower((value as? String ?? "").trimmingCharacters(in: .whitespaces)) }

    // MARK: - What it finds

    /// It has to know those that the filter uses.
    mutating func photos(in album: UInt64, _ filter: [String: Any], among photos: [MadeUpPhoto]) -> Set<UInt64> {
        let ids = Set(photos.filter { finds($0, filter) }.map(\.id))
        found[Int(album)] = ids
        return ids
    }

    private func finds(_ photo: MadeUpPhoto, _ filter: [String: Any]) -> Bool {
        if photo.isDeleted || photo.isBrowsed { return false }
        if let flag = filter["flag"] as? String, flag != photo.flag.rawValue { return false }
        if let label = filter["label"] as? String, label != photo.label?.rawValue { return false }
        if let labels = filter["labels"] as? [String], !labels.isEmpty, !labels.contains(photo.label?.rawValue ?? "") { return false }
        if let keyword = (filter["keyword"] as? String).map(Self.lower),
           !photo.keywords.map(Self.lower).contains(where: { $0 == keyword || $0.hasPrefix(keyword + "|") }) { return false }
        if let id = filter["album"] as? Int, !contains(id, photo) { return false }
        return (filter["ruleSet"] as? [String: Any]).map { matches($0, photo) } ?? true
    }

    private func contains(_ id: Int, _ photo: MadeUpPhoto) -> Bool { found[id]?.contains(photo.id) ?? false }

    private func matches(_ set: [String: Any], _ photo: MadeUpPhoto) -> Bool {
        let answers = (set["rules"] as? [[String: Any]] ?? []).map { rule in
            (rule["group"] as? [String: Any]).map { matches($0, photo) } ?? matches(rule: rule, photo)
        }
        return switch set["match"] as? String {
        case "all": answers.allSatisfy { $0 }
        case "any": answers.contains(true)
        default: !answers.contains(true)
        }
    }

    private func matches(rule: [String: Any], _ photo: MadeUpPhoto) -> Bool {
        let op = rule["op"] as? String ?? "", want = Self.want(rule["value"])
        switch rule["field"] as? String {
        case "label": return hasLabel(photo.label, want) == (op == "is")
        case "flag": return (photo.flag.rawValue == want || photo.flag == .reject && want == "rejected") == (op == "is")
        case "keywords": return hasKeyword(photo.keywords.map(Self.lower), op, want)
        case "keywordCount":
            let names = Set(photo.keywords.map { Self.lower($0.trimmingCharacters(in: .whitespaces)) }).subtracting([""])
            return isCount(names.count, op, rule["value"])
        case "filePath":
            return Self.has(Self.lower(photo.path), want.replacingOccurrences(of: "\\", with: "/")) == (op == "contains")
        case "captureDate": return date(photo.captured, op, rule["value"])
        case "album": return albumID(rule["value"]).map { contains($0, photo) } ?? false == (op == "is")
        default: return false
        }
    }

    private func hasLabel(_ label: Label?, _ want: String) -> Bool {
        guard let label else { return want == "none" }
        return label.rawValue == want || labelNames[label] == want
    }

    private func hasKeyword(_ keywords: [String], _ op: String, _ want: String) -> Bool {
        let words = want.split(separator: " ")
        return switch op {
        case "isEmpty": keywords.isEmpty
        case "isNotEmpty": !keywords.isEmpty
        case "contains": keywords.contains { keyword in words.allSatisfy { Self.has(keyword, String($0)) } }
        case "notContains": !keywords.contains { keyword in words.allSatisfy { Self.has(keyword, String($0)) } }
        case "is": keywords.contains { $0 == want || $0.components(separatedBy: "|").contains { $0.trimmingCharacters(in: .whitespaces) == want } }
        default: keywords.contains { $0.hasPrefix(want) }
        }
    }

    private func isCount(_ count: Int, _ op: String, _ value: Any?) -> Bool {
        func number(_ value: Any?) -> Double {
            (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? (value as? Double) ?? (value as? Int).map(Double.init) ?? .nan
        }
        let count = Double(count), want = number(value), both = (value as? [Any] ?? []).map(number)
        return switch op {
        case "is": count == want
        case "isNot": count != want
        case "gte": count >= want
        case "lte": count <= want
        case "gt": count > want
        case "lt": count < want
        default: (both.min()!...both.max()!).contains(count)
        }
    }

    /// Times are compared as text, character by character.
    private func date(_ captured: String?, _ op: String, _ value: Any?) -> Bool {
        guard let captured else { return false }
        func text(_ value: Any?) -> String { (value as? String ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T") }
        let want = text(value)
        switch op {
        case "is": return captured.hasPrefix(want)
        case "after": return captured > want && !captured.hasPrefix(want)
        case "before": return captured < want
        default:
            let both = (value as? [Any] ?? []).map(text)
            return captured >= both[0] && (captured <= both[1] || captured.hasPrefix(both[1]))
        }
    }

    private func albumID(_ value: Any?) -> Int? { value as? Int ?? (value as? String).flatMap(Int.init) }

    // MARK: - What chidori has

    func isKnown(_ filter: [String: Any]) -> Bool {
        if let rating = filter["rating"] as? Int, rating > 0 { return false }
        if filter["kind"] is String || filter["text"] as? String != "" || filter["flags"] != nil { return false }
        if let keyword = (filter["keyword"] as? String).map(Self.lower), !isNamed(where: { $0 == keyword || $0.hasPrefix(keyword + "|") }) { return false }
        if let id = filter["album"] as? Int, found[id] == nil { return false }
        guard let set = filter["ruleSet"] as? [String: Any] else { return true }
        func isKnownGroup(_ set: [String: Any]) -> Bool {
            let rules = set["rules"] as? [[String: Any]] ?? []
            return !rules.isEmpty && rules.allSatisfy { rule in
                if let group = rule["group"] as? [String: Any] { return isKnownGroup(group) }
                guard isKnown(rule: rule) else { return false }
                return rule["field"] as? String != "album" || albumID(rule["value"]).map { found[$0] != nil } ?? false
            }
        }
        return isKnownGroup(set)
    }

    /// There is such a keyword, and all of them are in chidori.
    private func isNamed(where fits: (String) -> Bool) -> Bool {
        let named = tree.filter(fits)
        return !named.isEmpty && !named.contains { keyword in leftOut.map { keyword == $0 || keyword.hasPrefix($0 + "|") } ?? false }
    }

    /// Whether it looks for a text in the path that chidori finds in other spellings too.
    func hasTextOfItsOwn(_ filter: [String: Any]) -> Bool {
        func isIn(_ rules: [String: Any]) -> Bool {
            (rules["rules"] as? [[String: Any]] ?? []).contains { rule in
                if let group = rule["group"] as? [String: Any] { return isIn(group) }
                let want = Self.want(rule["value"])
                return rule["field"] as? String == "filePath" && (want == "strasse" || !want.unicodeScalars.allSatisfy(\.isASCII))
            }
        }
        return (filter["ruleSet"] as? [String: Any]).map(isIn) ?? false
    }

    /// Whether a rule alone has to be taken over. The collections that it uses are another question.
    func isKnown(rule: [String: Any]) -> Bool {
        let op = rule["op"] as? String ?? "", want = Self.want(rule["value"])
        switch rule["field"] as? String {
        case "label": return op != "contains" && ([nil] + Label.allCases).contains { hasLabel($0, want) }
        case "flag": return want != "pick"
        case "keywords": return op.hasSuffix("mpty") || isNamed { hasKeyword([$0], op == "notContains" ? "contains" : op, want) }
        case "keywordCount":
            // LightCraft compares other numbers in a way of its own.
            guard !((rule["value"] as? [Any]) ?? [rule["value"] as Any]).contains(where: { $0 as? Double == 0.5 }) else { return false }
            // chidori has to be able to say it with "has no keyword".
            let answers = Set((1...9).map { isCount($0, op, rule["value"]) })
            return answers == [!isCount(0, op, rule["value"])]
        case "filePath":
            if ["library", "/", "photos/library/winter/", "/volumes/photos/library/winter", "/volumes/photos/library/summer/"].contains(want) { return false }
            guard want.hasPrefix("/volumes/") else { return true }
            // The same folder by the other mount point.
            let (own, other) = want.hasPrefix("/volumes/photos/") ? ("/photos/", "/photos-1/") : ("/photos-1/", "/photos/")
            return !paths.contains { $0.hasPrefix(want.replacingOccurrences(of: own, with: other)) }
        case "captureDate":
            guard let both = rule["value"] as? [String] else { return want != "2019-02-29" }
            let from = Self.want(both[0]), to = Self.want(both[1])
            return !both.contains("2019-02-29") && (from <= to || from.hasPrefix(to))
        case "album": return true
        default: return false
        }
    }
}
