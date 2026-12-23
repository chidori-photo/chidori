// Covers features/indexing/missing-files-and-folders.feature.
import Testing
import ChidoriDomain

private func known(
    _ id: Int64,
    missing: Bool,
    size: Int64 = 100,
    modifiedAt: Int64 = 1_000
) -> KnownFile {
    KnownFile(itemID: id, isMissing: missing, fileSize: size, modifiedAt: modifiedAt)
}

private func owner(of size: Int64 = 100, _ modifiedAt: Int64 = 1_000, among files: [KnownFile]) -> Int64? {
    KnownFile.owner(ofFileWithSize: size, modifiedAt: modifiedAt, among: files)?.itemID
}

@Test func presentItemKeepsItsFileEvenIfItChanged() {
    #expect(owner(among: [known(1, missing: false)]) == 1)
    #expect(owner(of: 200, 9_000, among: [known(1, missing: false)]) == 1)
    // It also wins over a missing one that was the same file.
    #expect(owner(among: [known(1, missing: false), known(2, missing: true)]) == 1)
    #expect(owner(of: 300, among: [known(1, missing: false), known(2, missing: true)]) == 1)
}

@Test func missingItemComesBackOnlyForTheSameFile() {
    #expect(owner(among: [known(1, missing: true)]) == 1)
    #expect(owner(of: 101, among: [known(1, missing: true)]) == nil)
    #expect(owner(of: 100, 2_000, among: [known(1, missing: true)]) == nil)
    #expect(owner(among: []) == nil)
}

@Test func missingItemTakesItsPlaceBackFromAnother() {
    let files = [known(1, missing: true), known(2, missing: false, size: 200)]
    #expect(owner(among: files) == 1)
    #expect(owner(of: 200, among: files) == 2)
}

@Test func newestOfSeveralFittingMissingItemsComesBack() {
    let files = [known(1, missing: true), known(3, missing: true), known(2, missing: true)]
    #expect(owner(among: files) == 3)
}

@Test(arguments: [
    (1_000, 1_999, true), (1_999, 2_000, false), (0, -1, false), (-1, -1_000, true),
    (-1_000, -1_001, false), (Int64.min, Int64.max, false), (Int64.min, Int64.min, true),
] as [(Int64, Int64, Bool)])
func modificationTimesAreComparedByWholeSeconds(lhs: Int64, rhs: Int64, areSame: Bool) {
    #expect(known(1, missing: true, modifiedAt: lhs).isSameFile(size: 100, modifiedAt: rhs) == areSame)
}

@Test(arguments: [(1_400, false), (2_000, true)] as [(Int64, Bool)])
func labeledItemRemembersAPhotoOnlyIfItsFileChanged(modifiedAt: Int64, isRemembered: Bool) throws {
    let hash = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let path = try RelativePath("Library/a.jpg")
    let item = try MediaItem(
        id: 1, volumeID: 1, folderID: 1, kind: .photo, path: path,
        metadata: .photo(PhotoMetadata(captureDate: 1)), fileSize: 100, modifiedAt: 1_000,
        dateAdded: 1, contentFingerprint: hash, colorLabel: .red
    )
    let draft = try MediaItemDraft(
        volumeID: 1, folderID: 1, kind: .photo, path: path,
        metadata: .photo(PhotoMetadata(captureDate: 2)), fileSize: 100, modifiedAt: modifiedAt,
        dateAdded: 1
    )
    #expect((item.replacedPhoto(after: draft)?.fingerprint == hash) == isRemembered)
}
