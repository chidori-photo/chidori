// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import Foundation
import Testing
@testable import LightCraftTakeover

/// What can happen to the name of a member. Without a refusal, the label or the keywords behind it
/// would be gone.
enum NameDamage: CaseIterable {
    /// The last letter is another one.
    case changed
    /// The first letter is written as `\u0061`, which means the same. LightCraft never does that.
    case escaped
    /// The same name and value come twice.
    case repeated
    /// The name is gone together with its value.
    case missing
}

/// One kind of object in the example library whose names the reader knows.
private struct KnownObject {
    let kind: String
    let path: [String]
    let isInSegment: Bool
}

/// All photos, albums, rules and listed keywords of the example, and the objects in them.
private func knownObjects(_ test: TestLibrary) throws -> [(KnownObject, names: [String])] {
    var objects: [(KnownObject, names: [String])] = []
    func look(at path: [String], _ kind: String, in root: NSMutableDictionary, isInSegment: Bool = false) throws {
        guard let object = try? member(path, of: root) else { return }
        let names = try #require(object.allKeys as? [String]).sorted()
        // The place of a rule says nothing about it.
        objects.append((KnownObject(kind: kind, path: path, isInSegment: isInSegment), names))
        if let rules = object["rules"] as? NSArray {
            for index in 0..<rules.count { try look(at: path + ["rules", "\(index)"], "rule", in: root) }
        }
        let inside = [
            "meta": "meta", "source": "source", "smart": "smart", "ruleSet": "ruleSet", "group": "ruleSet", "info": "info",
        ]
        for name in names {
            if let kind = inside[name] { try look(at: path + [name], kind, in: root, isInSegment: isInSegment) }
        }
    }
    func lookAtAll(_ path: [String], _ kind: String, in root: NSMutableDictionary, isInSegment: Bool = false) throws {
        for id in try #require(try member(path, of: root).allKeys as? [String]).sorted() {
            try look(at: path + [id], kind, in: root, isInSegment: isInSegment)
        }
    }
    try test.change("catalog.snap") { root in
        try lookAtAll(["catalog", "albums"], "album", in: root)
        try lookAtAll(["catalog", "keyword_list"], "keyword", in: root)
        try lookAtAll(["catalog", "stacks"], "stack", in: root)
    }
    try test.changeSegment { try lookAtAll(["photos"], "photo", in: $0, isInSegment: true) }
    return objects
}

/// Those that LightCraft leaves out if there is nothing to say. The others are always there.
private func isLeftOutIfEmpty(_ name: String, in kind: String) -> Bool {
    switch kind {
    case "album": ["smart", "order"].contains(name)
    case "smart": ["labels", "ruleSet"].contains(name)
    case "info": name == "synonyms"
    case "photo": !["id", "source", "file_name", "format", "width", "height", "imported", "develop"].contains(name)
    case "meta": true
    default: false
    }
}

@Test(arguments: NameDamage.allCases)
func aDamagedNameIsRefused(_ damage: NameDamage) throws {
    let test = try TestLibrary(.snapshot)
    var seen: Set<String> = []
    for (object, names) in try knownObjects(test) {
        for name in names where seen.insert("\(object.kind) \(name)").inserted {
            // The example has only one segment, so its name is the same each time.
            let file = try object.isInSegment ? test.segmentName() : "catalog.snap"
            let before = (snapshot: try test.text("catalog.snap"), file: try test.text(file))
            defer {
                try? test.write(before.file, to: file)
                try? test.write(before.snapshot, to: "catalog.snap")
                try? FileManager.default.removeItem(at: test.copy)
            }
            let escaped = String(format: "\\u%04x", try #require(name.utf8.first)) + name.dropFirst()
            func change(_ root: NSMutableDictionary) throws {
                let members = try member(object.path, of: root)
                switch damage {
                case .changed: members[name.dropLast() + "~"] = members[name]
                case .escaped, .repeated: members["@@"] = members[name]
                case .missing: break
                }
                if damage != .repeated { members.removeObject(forKey: name) }
            }
            let entry = try test.segmentEntry()
            try test.change(file, change)
            if damage == .escaped || damage == .repeated {
                try test.replace("\"@@\"", with: "\"\(damage == .escaped ? escaped : name)\"", in: file)
            }
            if object.isInSegment { try test.replace(entry, with: test.segmentEntry()) }

            let what: Comment = "\(name) in \(object.kind)"
            switch damage {
            case .changed: #expect(throws: LibraryRefusal.unknownKey(file: file, name.dropLast() + "~"), what) { try test.read() }
            case .escaped: #expect(throws: LibraryRefusal.unknownKey(file: file, escaped), what) { try test.read() }
            case .repeated: #expect(throws: LibraryRefusal.repeatedKey(file: file, name), what) { try test.read() }
            case .missing where isLeftOutIfEmpty(name, in: object.kind):
                #expect(throws: Never.self, what) { try test.read() }
            // Which member is missing depends on what the rule or the source is.
            case .missing where ["rule", "source"].contains(object.kind):
                #expect(throws: LibraryRefusal.self, what) { try test.read() }
            case .missing: #expect(throws: LibraryRefusal.missingKey(file: file, name), what) { try test.read() }
            }
        }
    }
    // So that the test can't look at nothing.
    #expect(seen.isSuperset(of: [
        "photo label", "photo flag", "photo deleted", "photo local", "photo copy_of", "meta keywords", "source path",
        "album parent", "album smart", "album order", "smart keyword", "smart labels", "ruleSet match", "rule field",
        "rule group", "keyword path", "info synonyms", "info includeOnExport", "stack id",
    ]))
}

/// The same for the changes in the log. Each kind is there at least once.
@Test(arguments: NameDamage.allCases)
func aDamagedNameInTheLogIsRefused(_ damage: NameDamage) throws {
    let test = try TestLibrary(.log)
    let before = try test.text("catalog.log")
    /// Those that LightCraft leaves out if there is nothing to say.
    let sometimes = ["relink format", "setContent preview_only", "setContent preview_checked", "setContent truncated"]
    var seen: Set<String> = []
    for index in before.split(separator: "\n").indices.enumerated().map(\.offset) {
        var change: NSMutableDictionary = [:]
        try test.changeLogLine(index) { text in
            change = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8), options: .mutableContainers) as? NSMutableDictionary)
            return text
        }
        #expect(try test.text("catalog.log") == before)
        let kind = try #require(change["op"] as? String), members = try #require(change as? [String: Any])
        for name in members.keys.sorted() where seen.insert("\(kind) \(name)").inserted {
            let escaped = String(format: "\\u%04x", try #require(name.utf8.first)) + name.dropFirst()
            try test.changeLogLine(index) { _ in
                var members = members
                let value = members[name]
                if damage != .repeated { members[name] = nil }
                if damage != .missing { members["@@"] = value }
                let text = String(decoding: try JSONSerialization.data(withJSONObject: members, options: .sortedKeys), as: UTF8.self)
                let new: String = switch damage { case .changed: name.dropLast() + "~"; case .escaped: escaped; default: name }
                return text.replacingOccurrences(of: "\"@@\"", with: "\"\(new)\"")
            }
            defer {
                try? test.write(before, to: "catalog.log")
                try? FileManager.default.removeItem(at: test.copy)
            }
            let what: Comment = "\(kind) \(name)"
            let isKind = name == "op"
            switch damage {
            case .missing where sometimes.contains("\(kind) \(name)"):
                #expect(throws: Never.self, what) { try test.read() }
            case .missing: #expect(throws: LibraryRefusal.missingKey(file: "catalog.log", name), what) { try test.read() }
            case .changed where !isKind:
                #expect(throws: LibraryRefusal.unknownKey(file: "catalog.log", name.dropLast() + "~"), what) { try test.read() }
            case .escaped where !isKind:
                #expect(throws: LibraryRefusal.unknownKey(file: "catalog.log", escaped), what) { try test.read() }
            case .changed, .escaped:
                #expect(throws: LibraryRefusal.missingKey(file: "catalog.log", "op"), what) { try test.read() }
            case .repeated: #expect(throws: LibraryRefusal.repeatedKey(file: "catalog.log", name), what) { try test.read() }
            }
        }
    }
    #expect(Set(seen.map { $0.split(separator: " ")[0] }).count == MemberNames.changes.count)
}

/// Names that are fine in other builds of LightCraft, and would change what this one means.
@Test func namesOfOtherBuildsAreRefused() throws {
    for (path, name, value) in [
        (["3"], "photo_order", [2, 1]), (["5", "smart"], "jpegOnly", true), (["5", "smart"], "missing", "label"),
        (["5", "smart"], "unlabeled", true),
    ] as [([String], String, any Sendable)] {
        let test = try TestLibrary(.snapshot)
        try test.change("catalog.snap") { try member(["catalog", "albums"] + path, of: $0)[name] = value }
        #expect(throws: LibraryRefusal.unknownKey(file: "catalog.snap", name)) { try test.read() }
    }
    for field in ["missing", "filmStock", "gpsArea", "gpsRadius"] {
        let test = try TestLibrary(.snapshot)
        try test.replace("\"field\":\"flag\"", with: "\"field\":\"\(field)\"")
        #expect(throws: LibraryRefusal.unknownValue(field: "field", field)) { try test.read() }
    }
}

/// These lists are new in the maintainer's build. The rules are handed on with them.
@Test func aFilterCanHaveListsOfAlbumsKeywordsDatesAndFolders() throws {
    let test = try TestLibrary(.snapshot)
    let lists: [String: any Sendable] = [
        "albums": [3], "keywords": ["Family"], "dates": ["2019"], "libraryFolders": ["/tmp"], "flags": ["pick"],
    ]
    try test.change("catalog.snap") { try member(["catalog", "albums", "5", "smart"], of: $0).addEntries(from: lists) }
    try test.replace("\"field\":\"flag\"", with: "\"field\":\"truncated\"")
    let rules = try #require(try test.read().albums[4].rules)
    let found = try #require(try JSONSerialization.jsonObject(with: rules) as? NSDictionary)
    for (name, value) in lists { #expect(found[name] as? NSObject == value as? NSObject, "\(name)") }
}

/// A file or a scene, never both.
@Test func aSourceIsWhatItSays() throws {
    func path(_ source: String) throws -> String? {
        let test = try TestLibrary(.snapshot)
        try test.replaceInSegment("\"source\":{\"type\":\"file\",\"path\":\"/tmp/lightcraft-example/Photos/2019/tower.png\"}", with: "\"source\":\(source)")
        return try #require(test.read().photos.first { $0.id == 3 }).path
    }
    #expect(try path(#"{"type":"file","path":"/a"}"#) == "/a")
    #expect(try path(#"{"type":"demo","scene":3}"#) == nil)
    for source in [
        #"{"type":"file","scene":3}"#, #"{"type":"file","path":"/a","scene":3}"#, #"{"type":"demo"}"#,
        #"{"type":"demo","path":"/a"}"#, #"{"type":"demo","scene":3,"path":"/a"}"#,
    ] {
        #expect(throws: LibraryRefusal.self, "\(source)") { try path(source) }
    }
}

/// Albums, keywords without photos and names of labels have no checksum. If a library with one wrong
/// byte is read, then either everything is as before, or a value changed: nothing is just gone.
///
/// The segments and the log have checksums, so nothing at all may change there.
@Test(arguments: [("catalog.snap", 7), ("catalog.log", 11), ("segments/1-300.json", 7)])
func aWrongByteChangesAValueOrIsRefused(_ name: String, step: Int) throws {
    let test = try TestLibrary(.random1)
    let original = Array(try test.text(name).utf8)
    let expected = try contents(test)
    #expect(expected.photos.count == 27)
    // The log isn't one JSON value, but nothing in it may change.
    let expectedShape = name == "catalog.snap" ? shape(try JSONSerialization.jsonObject(with: Data(original))) : ""
    let wrong = Array("{}[]\",:\\0129-.ntfx \u{7F}".utf8)
    var readCount = 0
    // Every byte would take a minute. The step has no factor in common with the wrong bytes.
    for place in stride(from: 0, to: original.count, by: step) {
        var bytes = original
        bytes[place] = wrong[place / step % wrong.count]
        try Data(bytes).write(to: test.library.appending(path: name))
        guard let found = try? contents(test) else { continue }
        readCount += 1
        if found == expected { continue }
        guard name == "catalog.snap" else {
            Issue.record("byte \(place)")
            continue
        }
        #expect(shape(try JSONSerialization.jsonObject(with: Data(bytes))) == expectedShape, "byte \(place)")
    }
    #expect(readCount > 0 || name != "catalog.snap")
}

private struct Contents: Equatable {
    let photos: [LightCraftPhoto]
    let keywords: [LightCraftKeyword]
    let labelNames: [String: String]
    let albums: [LightCraftAlbum]
}

private func contents(_ test: TestLibrary) throws -> Contents {
    defer { try? FileManager.default.removeItem(at: test.copy) }
    let library = try test.read()
    return Contents(
        photos: try library.photos, keywords: library.keywords,
        labelNames: Dictionary(uniqueKeysWithValues: library.labelNames.map { ($0.rawValue, $1) }), albums: library.albums)
}

/// The names and kinds of everything in JSON, without the values.
private func shape(_ json: Any) -> String {
    switch json {
    case let object as [String: Any]: "{" + object.sorted { $0.key < $1.key }.map { "\($0.key):\(shape($0.value))" }.joined(separator: ",") + "}"
    case let array as [Any]: "[" + Set(array.map(shape)).sorted().joined(separator: ",") + "]"
    case is NSNull: "null"
    case is String: "text"
    default: "number"
    }
}
