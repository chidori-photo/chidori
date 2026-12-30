// Covers choosing one of several names in features/indexing/name-conflicts.feature
// and features/paths/canonical-paths.feature.
import Testing
@testable import ChidoriDomain

/// Swift's `==` calls the NFC and NFD forms of a string equal, so tests compare
/// the stored bytes.
private func bytes(_ text: String?) -> [UInt8]? {
    text.map { Array($0.utf8) }
}

private func resolve(_ names: [String], catalog: String? = nil) throws -> [ListedPath] {
    let known = try catalog.map { try RelativePath("Library/" + $0) }
    return ListedPath.resolve(try names.map { try RelativePath("Library/" + $0) }) { key in
        known?.canonicalKey == key ? known : nil
    }
}

private let nfc = "Caf\u{00E9}"
private let nfd = "Cafe\u{0301}"

@Test(arguments: [
    // Uppercase letters come before lowercase ones, and "e" before "é".
    (["trip", "Trip"], "Trip", "trip"),
    ([nfc, nfd], nfd, nfc),
    ([nfd, nfc], nfd, nfc),
    (["Stra\u{00DF}e.jpg", "Strasse.jpg"], "Strasse.jpg", "Stra\u{00DF}e.jpg"),
    (["\u{FB01}le.jpg", "file.jpg"], "file.jpg", "\u{FB01}le.jpg"),
    (["trip", "TRIP", "Trip"], "TRIP", "Trip"),
])
func firstNameInByteOrderIsUsed(names: [String], used: String, other: String) throws {
    let listed = try resolve(names)
    #expect(listed.count == 1)
    #expect(bytes(listed.first?.path.lastComponent) == bytes(used))
    #expect(bytes(listed.first?.otherName) == bytes(other))
    #expect(bytes(names[listed.first?.index ?? 0]) == bytes(used))
}

@Test(arguments: [
    (["Trip", "trip"], "trip", "Trip"),
    ([nfd, nfc], nfc, nfd),
    (["TRIP", "Trip", "trip"], "Trip", "TRIP"),
    (["TRIP", "Trip", "trip"], "trip", "TRIP"),
    (["TRIP", "Trip", "trip"], "TRIP", "Trip"),
])
func nameInTheCatalogStays(names: [String], known: String, other: String) throws {
    let listed = try resolve(names, catalog: known)
    #expect(listed.count == 1)
    #expect(bytes(listed.first?.path.lastComponent) == bytes(known))
    #expect(bytes(listed.first?.otherName) == bytes(other))
}

/// Then there is only one name.
@Test(arguments: [nil, "Trip", "trip"])
func aNameThatIsListedTwiceIsNotItsOwnSecondName(known: String?) throws {
    let twice = try resolve(["Trip", "Trip"], catalog: known)
    #expect(twice.map(\.path.lastComponent) == ["Trip"])
    #expect(twice.map(\.otherName) == [nil])
    let withAnother = try resolve(["Trip", "trip", "Trip", "trip"], catalog: known)
    #expect(withAnother.map(\.path.lastComponent) == [known ?? "Trip"])
    #expect(withAnother.map(\.otherName) == [known == "trip" ? "Trip" : "trip"])
}

@Test func nameThatIsNoLongerListedIsReplaced() throws {
    let listed = try resolve(["trip", "Trip"], catalog: "TRIP")
    #expect(listed.map(\.path.lastComponent) == ["Trip"])
    #expect(listed.map(\.otherName) == ["trip"])
}

@Test func differentNamesAreAllListedInByteOrder() throws {
    let listed = try resolve(["b.jpg", "B.png", "a.jpg"])
    #expect(listed.map(\.path.lastComponent) == ["B.png", "a.jpg", "b.jpg"])
    #expect(listed.map(\.index) == [1, 2, 0])
    #expect(listed.allSatisfy { $0.otherName == nil })
}

@Test func onlyNamesInAnotherUnicodeFormLookIdentical() throws {
    let accented = try RelativePath("Library/" + nfc)
    #expect(NameConflict(kind: .folder, path: accented, otherName: nfd).looksIdentical)
    let trip = try RelativePath("Library/Trip")
    #expect(!NameConflict(kind: .folder, path: trip, otherName: "trip").looksIdentical)
}
