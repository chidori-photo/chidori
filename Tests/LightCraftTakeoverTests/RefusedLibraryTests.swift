// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import Foundation
import Testing
@testable import LightCraftTakeover

/// One change to the example `snapshot`, after which it must not be read.
struct Damage: CustomTestStringConvertible, Sendable {
    let refusal: LibraryRefusal
    let old: String
    let new: String
    var isInSegment = false
    var testDescription: String { "\(old) → \(new)" }

    init(_ refusal: LibraryRefusal, _ old: String, _ new: String, isInSegment: Bool = false) {
        self.refusal = refusal
        self.old = old
        self.new = new
        self.isInSegment = isInSegment
    }
}

private func expect(_ refusal: LibraryRefusal, _ test: TestLibrary, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(throws: refusal, sourceLocation: sourceLocation) { try test.read() }
    #expect(!FileManager.default.fileExists(atPath: test.copy.path), sourceLocation: sourceLocation)
}

private func expect(_ damage: Damage) throws {
    let test = try TestLibrary(.snapshot)
    if damage.isInSegment {
        try test.replaceInSegment(damage.old, with: damage.new)
    } else {
        try test.replace(damage.old, with: damage.new)
    }
    expect(damage.refusal, test)
}

// MARK: - The folder and its lock

@Test func aLibraryThatIsOpenIsRefused() throws {
    let test = try TestLibrary(.snapshot)
    // As LightCraft does it. A second opening of the file is a stranger to the lock, also in
    // the same program.
    let lightCraft = open(test.library.appending(path: "catalog.lock").path, O_RDWR)
    try #require(flock(lightCraft, LOCK_EX | LOCK_NB) == 0)
    expect(.isOpen, test)
    close(lightCraft)
    _ = try test.read()
}

@Test func nobodyCanOpenTheLibraryWhileItIsCloned() throws {
    let test = try TestLibrary(.snapshot)
    let lock = test.library.appending(path: "catalog.lock")
    let lightCraft = open(lock.path, O_RDWR)
    defer { close(lightCraft) }
    var copies: [Int32] = []
    defer { copies.forEach { close($0) } }
    try withLibraryLock(test.library) {
        #expect(flock(lightCraft, LOCK_EX | LOCK_NB) == -1)
        #expect(errno == EWOULDBLOCK)
        // A program that is just being started has copies of all open files for a moment. The
        // lock has to end anyway.
        var status = stat()
        try #require(stat(lock.path, &status) == 0)
        let ours = (0..<getdtablesize()).filter { file in
            var other = stat()
            return file != lightCraft && fstat(file, &other) == 0 && other.st_ino == status.st_ino && other.st_dev == status.st_dev
        }
        #expect(ours.count == 1)
        copies = ours.map { dup($0) }
    }
    #expect(flock(lightCraft, LOCK_EX | LOCK_NB) == 0)
}

@Test func aLockFileIsNeverMade() throws {
    let test = try TestLibrary(.snapshot)
    let lock = test.library.appending(path: "catalog.lock")
    try FileManager.default.removeItem(at: lock)
    expect(.noLockFile, test)
    #expect(!FileManager.default.fileExists(atPath: lock.path))
}

@Test func aFolderWithoutALibraryIsRefused() throws {
    let test = try TestLibrary(.snapshot)
    try FileManager.default.removeItem(at: test.library.appending(path: "catalog.snap"))
    expect(.notALibrary, test)
    try FileManager.default.removeItem(at: test.library)
    expect(.notALibrary, test)
}

/// A link could lead to another library.
@Test(arguments: ["catalog.lock", "catalog.snap", "catalog.log", "segments"])
func linksAreNotFollowed(name: String) throws {
    let test = try TestLibrary(.snapshot)
    let elsewhere = test.base.appending(path: "elsewhere")
    try FileManager.default.moveItem(at: test.library.appending(path: name), to: elsewhere)
    try FileManager.default.createSymbolicLink(at: test.library.appending(path: name), withDestinationURL: elsewhere)
    expect(.notAFile(name), test)
}

@Test(arguments: ["catalog.snap", "catalog.log", "segments"])
func somethingElseInPlaceOfAFileIsRefused(name: String) throws {
    let test = try TestLibrary(.snapshot)
    let place = test.library.appending(path: name)
    try FileManager.default.removeItem(at: place)
    if name == "segments" {
        try test.write("", to: name)
    } else {
        // Opening one would wait for somebody who writes into it.
        try #require(mkfifo(place.path, 0o600) == 0)
    }
    expect(.notAFile(name), test)
}

@Test func theCopyGoesIntoANewFolderOutsideOfTheLibrary() throws {
    let test = try TestLibrary(.snapshot)
    let link = test.base.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: test.library.appending(path: "segments"))
    let before = try test.state()
    for inside in [test.library.appending(path: "copy"), link.appending(path: "copy")] {
        #expect(throws: LibraryRefusal.copyInsideLibrary) { try LightCraftLibrary(cloning: test.library, to: inside) }
    }
    #expect(try test.state() == before)

    // What is there already may be from an earlier run, and stays.
    _ = try test.read()
    #expect(throws: LibraryRefusal.copyExists) { try test.read() }
    #expect(FileManager.default.fileExists(atPath: test.copy.appending(path: "catalog.snap").path))
}

// MARK: - The layout

@Test(arguments: [
    // Newer, older, and one that only segments can have.
    Damage(.unsupportedVersion(file: "catalog.snap", 16), "\"version\":15", "\"version\":16"),
    Damage(.unsupportedVersion(file: "catalog.snap", 14), "\"version\":15", "\"version\":14"),
    Damage(.unsupportedVersion(file: "catalog.snap", 11), "\"version\":15", "\"version\":11"),
    Damage(.unsupportedVersion(file: "segments/1-25.json", 14), "\"version\":15", "\"version\":14", isInSegment: true),
    Damage(.unsupportedVersion(file: "segments/1-25.json", 18), "\"version\":15", "\"version\":18", isInSegment: true),
    Damage(.missingKey(file: "catalog.snap", "next_stack"), "\"next_stack\":2,", ""),
    Damage(.unknownFormat(file: "catalog.snap", "other"), "\"lightcraft-catalog\"", "\"other\""),
    Damage(.unknownFormat(file: "segments/1-25.json", "other"), "\"lightcraft-catalog-segment\"", "\"other\"", isInSegment: true),
    Damage(.unknownKey(file: "segments/1-25.json", "more"), "{\"format\"", "{\"more\":1,\"format\"", isInSegment: true),
    Damage(.unknownKey(file: "catalog.snap", "more"), "{\"format\"", "{\"more\":1,\"format\""),
    Damage(.unknownKey(file: "catalog.snap", "photo_files"), "\"next_album\"", "\"photo_files\":[],\"next_album\""),
    // Escaped, which means the same. LightCraft never does that.
    Damage(.unknownKey(file: "catalog.snap", "\\u0073eq"), "\"seq\":25", "\"\\u0073eq\":25"),
    Damage(.unknownKey(file: "catalog.snap", "\\u0061lbums"), "\"albums\":{", "\"\\u0061lbums\":{"),
    Damage(.repeatedKey(file: "catalog.snap", "seq"), "\"seq\":25", "\"seq\":24,\"seq\":25"),
    Damage(.repeatedKey(file: "catalog.snap", "photos"), "{\"photos\":{},", "{\"photos\":{},\"photos\":{},"),
    Damage(.missingKey(file: "catalog.snap", "seq"), "\"seq\":25,", ""),
    Damage(.unknownKey(file: "catalog.snap", "firsT"), "\"first\":1", "\"firsT\":1"),
    Damage(.repeatedKey(file: "catalog.snap", "first"), "\"first\":1", "\"first\":1,\"first\":1"),
    Damage(.missingKey(file: "catalog.snap", "first"), "\"first\":1,", ""),
    Damage(.photosInBothPlaces, "\"catalog\":{\"photos\":{}", "\"catalog\":{\"photos\":{\"1\":{}}"),
])
func anUnknownLayoutIsRefused(_ damage: Damage) throws {
    try expect(damage)
}

@Test(arguments: ["defaults", "segments", "photos"])
func aSnapshotWithoutOneOfItsPartsIsRefused(name: String) throws {
    let test = try TestLibrary(.snapshot)
    try test.change("catalog.snap") { $0.removeObject(forKey: name) }
    expect(.missingKey(file: "catalog.snap", name), test)
}

/// As when a disk was full, or a copy of the library wasn't finished.
@Test func aFileThatIsCutOffAnywhereIsRefused() throws {
    let test = try TestLibrary(.snapshot)
    let whole = Data(try test.text("catalog.snap").utf8)
    // The last byte is a line break.
    for length in Array(stride(from: 0, to: whole.count - 1, by: whole.count / 60)) + [whole.count - 2] {
        try whole.prefix(length).write(to: test.library.appending(path: "catalog.snap"))
        #expect("\(length) bytes") { try test.read() } throws: { error in
            guard case LibraryRefusal.unreadable(file: "catalog.snap", byte: _) = error else { return false }
            return true
        }
    }
    try (whole + Data("{}".utf8)).write(to: test.library.appending(path: "catalog.snap"))
    expect(.unreadable(file: "catalog.snap", byte: whole.count), test)
}

// MARK: - Segments

@Test func aSegmentThatIsNotAsTheSnapshotSaysIsRefused() throws {
    func damaged(_ damage: SegmentDamage, _ change: (TestLibrary) throws -> Void) throws {
        let test = try TestLibrary(.snapshot)
        let name = try test.segmentName()
        try change(test)
        expect(.damagedSegment(name, damage), test)
    }
    try damaged(.missing) { try FileManager.default.removeItem(at: $0.library.appending(path: $0.segmentName())) }
    try damaged(.size) { try $0.write($0.text($0.segmentName()) + "\n", to: $0.segmentName()) }
    try damaged(.checksum) { try $0.replace("\"flag\":\"reject\"", with: "\"flag\":\"picked\"", in: $0.segmentName()) }
    try damaged(.photoCount) { test in
        let name = try test.segmentName()
        try test.replace("\"photos\":7,\"bytes\"", with: "\"photos\":8,\"bytes\"")
        try test.replace("],\"photos\":7}", with: "],\"photos\":8}")
        #expect(try test.segmentName() == name)
    }
    try damaged(.idRange) { try $0.replace("\"first\":1,", with: "\"first\":2,") }
}

@Test func photosOfTheNextSegmentAreRefused() throws {
    let test = try TestLibrary(.snapshot)
    let name = try test.segmentName()
    try test.replace("\"segments\":[{", with: "\"segments\":[{\"name\":\"\(name)\",\"first\":0,\"photos\":0,\(test.segmentEntry())},{")
    // The same file twice.
    expect(.invalidSegmentList(name), test)

    let other = try TestLibrary(.snapshot)
    let empty = #"{"format":"lightcraft-catalog-segment","version":15,"photos":{}}"#
    try other.write(empty, to: "segments/5-22.json")
    let entry = "{\"name\":\"segments/5-22.json\",\"first\":5,\"photos\":0,\"bytes\":\(empty.utf8.count),\"crc\":\(Data(empty.utf8).withUnsafeBytes(crc32))}"
    try other.replace("}],\"photos\":7}", with: "},\(entry)],\"photos\":7}")
    expect(.damagedSegment(name, .idRange), other)

    // Not in the order of the IDs.
    try other.replace("\"first\":5,", with: "\"first\":1,")
    expect(.invalidSegmentList("segments/5-22.json"), other)
}

@Test(arguments: ["../segments/1-1.json", "segments/../catalog.snap", "/etc/hosts", "segments/1.txt", "segments/a.json"])
func aSegmentsNameCannotLeadElsewhere(name: String) throws {
    let test = try TestLibrary(.snapshot)
    try test.replace("\"name\":\"\(test.segmentName())\"", with: "\"name\":\"\(name)\"")
    expect(.invalidSegmentList(name), test)
}

@Test func anIncompleteListOfSegmentsIsRefused() throws {
    let test = try TestLibrary(.snapshot)
    try test.replace("],\"photos\":7}", with: "],\"photos\":8}")
    expect(.wrongPhotoCount(expected: 8, found: 7), test)
}

// MARK: - Moves

/// Until LightCraft has looked where the files are, it can have the paths from before.
@Test func aLibraryWithUnfinishedMovesIsRefused() throws {
    let test = try TestLibrary(.snapshot)
    let moves = test.library.appending(path: "moves")
    try FileManager.default.createDirectory(at: moves, withIntermediateDirectories: false)
    // These say nothing about paths, or were never finished before anything was moved.
    try test.write("[1]", to: "moves/held-sidecars")
    try test.write("{", to: "moves/move-1-2-0.json.tmp")
    _ = try test.read()
    try FileManager.default.removeItem(at: test.copy)
    for name in ["moves/move-1-2-0.json", "moves/move-1-3-1.json"] {
        try test.write(#"{"version":1,"moves":[["/a/1.jpg","/b/1.jpg"]]}"#, to: name)
    }
    expect(.unfinishedMoves(2), test)

    try FileManager.default.removeItem(at: moves)
    try FileManager.default.createSymbolicLink(at: moves, withDestinationURL: test.base)
    expect(.notAFile("moves"), test)
}

// MARK: - The log

/// If LightCraft is stopped right after it wrote the snapshot, the log still has all changes.
@Test func changesThatTheSnapshotHasAreNotMadeAgain() throws {
    let test = try TestLibrary(.snapshot)
    try #require(try test.text("catalog.log").split(separator: "\n").count == 24)
    let photos = try test.read().photos
    try FileManager.default.removeItem(at: test.copy)

    try test.write("", to: "catalog.log")
    #expect(try test.read().photos == photos)
    try FileManager.default.removeItem(at: test.copy)

    try FileManager.default.removeItem(at: test.library.appending(path: "catalog.log"))
    #expect(try test.read().photos == photos)
}

@Test func aLogWithAGapIsRefused() throws {
    func refused(_ line: Int, _ numbers: [UInt64]) throws {
        let test = try TestLibrary(.snapshot)
        let change = #"{"op":"setLabel","id":2,"label":"red"}"#
        try test.write(numbers.map { logLine($0, change) + "\n" }.joined(), to: "catalog.log")
        expect(.missingChange(beforeLine: line), test)
    }
    // The snapshot has 25.
    try refused(1, [27])
    try refused(3, [25, 26, 28])
    try refused(2, [26, 26])
    try refused(2, [24, 26])
    try refused(2, [26, 25])
    try refused(1, [0, 1])
    // Those at the end are gone.
    try refused(3, [22, 23])
}

@Test func aLineOfTheLogThatCannotBeReadIsRefused() throws {
    func damaged(line: Int, _ change: (String) throws -> String) throws {
        let test = try TestLibrary(.snapshot)
        try test.write(change(test.text("catalog.log")), to: "catalog.log")
        expect(.unreadableLogLine(line), test)
    }
    // Cut off, which LightCraft would ignore at the end.
    try damaged(line: 24) { String($0.dropLast(20)) }
    // Another value than the checksum is for.
    try damaged(line: 7) { $0.replacingOccurrences(of: "\"id\":1,\"label\":\"red\"", with: "\"id\":2,\"label\":\"red\"") }
    try damaged(line: 25) { $0 + "{\"seq\":26,\"op\":{}}\n" }
    try damaged(line: 25) { $0 + "\0\0\0\0" }
    // The checksum fits, and LightCraft couldn't read this.
    let change = "{\"op\":\"setDeleted\",\"id\":5,\"deleted\":true}"
    let checksum = Data(change.utf8).withUnsafeBytes(crc32)
    for numbers in [("99", "26"), ("26", "99")] {
        try damaged(line: 25) { $0 + "{\"seq\":\(numbers.0),\"crc\":\(checksum),\"op\":\(change),\"seq\":\(numbers.1)}\n" }
    }
    try damaged(line: 1) { "{\"seq\":-1,\"crc\":0,\"op\":{}}\n" + $0 }
}

/// Another build has written it, so nobody knows what is missing. That is also so if the snapshot
/// has it already.
@Test func aChangeThatIsNotKnownIsRefused() throws {
    let changes: [(LibraryRefusal, String)] = [
        (.unknownValue(field: "op", "setMood"), #"{"op":"setMood","id":1}"#),
        (.unknownValue(field: "op", "setMood"), #"{"op":"batch","ops":[{"op":"batch","ops":[{"op":"setMood","id":1}]}]}"#),
        (.unknownValue(field: "label", "pink"), #"{"op":"setLabel","id":1,"label":"pink"}"#),
        (.unknownValue(field: "flag", "maybe"), #"{"op":"setFlag","id":1,"flag":"maybe"}"#),
        (.unknownValue(field: "field", "mood"),
         #"{"op":"setAlbumRules","id":4,"rules":{"ruleSet":{"match":"all","rules":[{"field":"mood","op":"is","value":1}]}}}"#),
        (.missingKey(file: "catalog.log", "op"), #"{"id":1}"#),
    ]
    for (refusal, change) in changes {
        let test = try TestLibrary(.snapshot)
        try test.writeLog([change])
        expect(refusal, test)
        try test.write(logLine(25, change), to: "catalog.log")
        expect(refusal, test)
    }
}

/// LightCraft only writes down what it could do. So a change that can't be made means that the
/// files don't belong together.
@Test func aChangeThatCannotBeMadeIsRefused() throws {
    let photo = """
        {"id":ID,"source":{"type":"file","path":"/a.jpg"},"file_name":"a.jpg","format":"JPEG","width":1,"height":1,\
        "imported":"2026-12-27T02:28:36","develop":{}}
        """
    func add(_ id: Int) -> String { #"{"op":"addPhoto","photo":\#(photo.replacing("ID", with: "\(id)"))}"# }
    func album(_ id: Int, in parent: String) -> String {
        #"{"op":"addAlbum","album":{"id":\#(id),"name":"","parent":\#(parent),"folder":true,"photos":[],"cover":null}}"#
    }
    func refused(_ line: Int, _ changes: [String]) throws {
        let test = try TestLibrary(.snapshot)
        try test.writeLog(changes)
        expect(.impossibleChange(line: line), test)
    }
    let label = #"{"op":"setLabel","id":ID,"label":"red"}"#
    try refused(1, [label.replacing("ID", with: "99")])
    // Also if the takeover doesn't need what changed.
    try refused(1, [#"{"op":"setAnalysis","id":99,"analysis":null}"#])
    try refused(1, [#"{"op":"removePhoto","id":99}"#])
    try refused(1, [add(2)])
    try refused(2, [add(50), add(50)])
    try refused(2, [#"{"op":"removePhoto","id":2}"#, label.replacing("ID", with: "2")])
    try refused(2, [#"{"op":"removePhoto","id":2}"#, #"{"op":"removePhoto","id":2}"#])
    try refused(1, [album(1, in: "null")])
    try refused(1, [#"{"op":"renameAlbum","id":99,"name":"a"}"#])
    try refused(1, [#"{"op":"removeAlbum","id":99}"#])
    // It isn't empty.
    try refused(1, [#"{"op":"removeAlbum","id":1}"#])
    try refused(1, [#"{"op":"setAlbumRules","id":3,"rules":RULES}"#
        .replacing("RULES", with: try #require(try rulesOfTheExample()))])
    try refused(1, [#"{"op":"setKeyword","path":" | ","info":null}"#])
    try refused(2, [add(50), #"{"op":"batch","ops":[{"op":"removePhoto","id":50},{"op":"removePhoto","id":50}]}"#])

    let loop = try TestLibrary(.snapshot)
    try loop.writeLog([#"{"op":"moveAlbum","id":1,"parent":2}"#])
    expect(.albumInsideItself(1), loop)
    let orphan = try TestLibrary(.snapshot)
    try orphan.writeLog([album(9, in: "3")])
    expect(.invalidParent(album: 9), orphan)
}

private func rulesOfTheExample() throws -> String? {
    let test = try TestLibrary(.snapshot)
    return try test.read().albums[4].rules.map { String(decoding: $0, as: UTF8.self) }
}

// MARK: - What LightCraft would repair

@Test(arguments: [
    Damage(.wrongID(.photo, 3), "\"3\":{\"id\":3,\"source\"", "\"3\":{\"id\":4,\"source\"", isInSegment: true),
    Damage(.unorderedID(.photo, 2), "\"3\":{\"id\":3,\"source\"", "\"2\":{\"id\":2,\"source\"", isInSegment: true),
    Damage(.wrongID(.album, 2), "\"2\":{\"id\":2,\"name\":\"2019\"", "\"2\":{\"id\":9,\"name\":\"2019\""),
    Damage(.unorderedID(.album, 1), "\"2\":{\"id\":2,\"name\":\"2019\"", "\"1\":{\"id\":1,\"name\":\"2019\""),
    Damage(.wrongID(.stack, 1), "\"stacks\":{\"1\":{\"id\":1", "\"stacks\":{\"1\":{\"id\":2"),
    Damage(.usedNextID(.photo), "\"next_photo\":8", "\"next_photo\":7"),
    Damage(.usedNextID(.album), "\"next_album\":7", "\"next_album\":6"),
    // One that isn't there, one that isn't a folder, and three ways of going round in circles.
    Damage(.invalidParent(album: 2), "\"name\":\"2019\",\"parent\":1", "\"name\":\"2019\",\"parent\":8"),
    Damage(.invalidParent(album: 2), "\"name\":\"2019\",\"parent\":1", "\"name\":\"2019\",\"parent\":3"),
    Damage(.albumInsideItself(1), "\"name\":\"Projects\",\"parent\":null", "\"name\":\"Projects\",\"parent\":1"),
    Damage(.albumInsideItself(1), "\"name\":\"Projects\",\"parent\":null", "\"name\":\"Projects\",\"parent\":2"),
    Damage(.albumInsideItself(2), "\"name\":\"2019\",\"parent\":1", "\"name\":\"2019\",\"parent\":2"),
])
func whatLightCraftWouldRepairIsRefused(_ damage: Damage) throws {
    try expect(damage)
}

// MARK: - Values

@Test(arguments: [
    Damage(.unknownValue(field: "flag", "maybe"), "\"flag\":\"reject\"", "\"flag\":\"maybe\"", isInSegment: true),
    Damage(.unknownValue(field: "label", "pink"), "\"label\":\"purple\"", "\"label\":\"pink\"", isInSegment: true),
    Damage(.unknownValue(field: "label_names", "pink"), "\"label_names\":{\"red\"", "\"label_names\":{\"pink\""),
    Damage(.unknownValue(field: "labels", "pink"), "\"labels\":[\"red\"", "\"labels\":[\"pink\""),
    Damage(.unknownKey(file: "catalog.snap", "moods"), "\"keyword\":\"Places|Italy\"", "\"moods\":\"Places|Italy\""),
    Damage(.unknownValue(field: "field", "mood"), "\"field\":\"flag\"", "\"field\":\"mood\""),
    // Inside a group.
    Damage(.unknownValue(field: "field", "mood"), "\"field\":\"keywords\"", "\"field\":\"mood\""),
    Damage(.unknownValue(field: "match", "most"), "\"match\":\"none\"", "\"match\":\"most\""),
    Damage(.unknownKey(file: "catalog.snap", "unless"), "\"field\":\"keywords\"", "\"unless\":1,\"field\":\"keywords\""),
    Damage(.unknownKey(file: "catalog.snap", "limit"), "\"match\":\"any\"", "\"limit\":5,\"match\":\"any\""),
    Damage(.unknownValue(field: "source", "cloud"), "\"source\":{\"type\":\"file\",\"path\":\"/tmp/lightcraft-example/Photos/2019/tower.png\"",
           "\"source\":{\"type\":\"cloud\",\"path\":\"x\"", isInSegment: true),
    // These would be another number without what follows.
    Damage(.unreadable(file: "catalog.snap", byte: 43), "\"version\":15", "\"version\":15.9"),
    Damage(.repeatedKey(file: "catalog.snap", "red"), "\"label_names\":{\"red\"", "\"label_names\":{\"red\":\"\",\"red\""),
])
func anUnknownValueIsRefused(_ damage: Damage) throws {
    try expect(damage)
}

/// The reader only counts most of these, or keeps that there is one.
@Test(arguments: [
    ("\"photos\":[1,2],\"cover\"", "\"photos\":[1,nul],\"cover\""), ("\"cover\":1", "\"cover\":2ull"), ("\"order\":2", "\"order\":-"),
    ("\"synonyms\":[\"Lutetia\"", "\"synonyms\":[-"),
])
func aDamagedNumberOrTextIsRefused(old: String, new: String) throws {
    let test = try TestLibrary(.snapshot)
    try test.replace(old, with: new)
    #expect(throws: LibraryRefusal.self) { try test.read() }
}

@Test func aDamagedPhotoIDIsRefused() throws {
    let test = try TestLibrary(.snapshot)
    try test.replaceInSegment("\"3\":{\"id\":3,\"source\"", with: "\"3 x\":{\"id\":3,\"source\"")
    #expect(throws: LibraryRefusal.self) { try test.read() }
}

/// The filter of a smart album has these outside of its rules.
@Test(arguments: [
    ("flag", ["flag": "maybe"]), ("label", ["label": "maybe"]), ("flags", ["flags": ["none", "maybe"]]),
] as [(String, [String: any Sendable])])
func anUnknownFlagOrLabelInAFilterIsRefused(field: String, members: [String: any Sendable]) throws {
    let test = try TestLibrary(.snapshot)
    try test.change("catalog.snap") { try member(["catalog", "albums", "5", "smart"], of: $0).addEntries(from: members) }
    expect(.unknownValue(field: field, "maybe"), test)
}
