// Covers features/indexing/missing-files-and-folders.feature.
import Testing
import ChidoriDomain

private func known(
    _ id: Int64,
    missing: Bool,
    size: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    labeledHash: ContentFingerprint?? = .none
) -> KnownFile {
    KnownFile(
        itemID: id, isMissing: missing, fileSize: size, modifiedAt: modifiedAt,
        isAnnotated: labeledHash != nil, fingerprint: labeledHash ?? nil
    )
}

private func hash(_ digit: Character) throws -> ContentFingerprint {
    try ContentFingerprint(fileSize: 100, sha256: String(repeating: digit, count: 64))
}

private func owner(
    of size: Int64 = 100, _ modifiedAt: Int64 = 1_000, hash: ContentFingerprint? = nil, among files: [KnownFile]
) -> Int64? {
    KnownFile.owner(ofFileWithSize: size, modifiedAt: modifiedAt, fingerprint: hash, among: files)?.itemID
}

@Test func presentItemWithoutALabelKeepsItsPlaceEvenIfTheFileChanged() {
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

@Test func labeledItemOnlyKeepsThePhotoItWasGivenTo() throws {
    let labeled = [known(1, missing: false, labeledHash: .some(try hash("a")))]
    #expect(owner(among: labeled) == 1)
    #expect(owner(of: 100, 1_400, among: labeled) == 1)
    #expect(owner(of: 100, 2_000, hash: try hash("a"), among: labeled) == 1)
    #expect(owner(of: 100, 2_000, hash: try hash("b"), among: labeled) == nil)
    #expect(owner(of: 100, 2_000, among: labeled) == nil)
    // Two unknown fingerprints aren't the same.
    let unknown = [known(1, missing: false, labeledHash: .some(nil))]
    #expect(owner(among: unknown) == 1)
    #expect(owner(of: 100, 2_000, among: unknown) == nil)
    #expect(owner(of: 100, 2_000, hash: try hash("a"), among: unknown) == nil)
    // A missing item that fits comes first.
    #expect(owner(of: 100, 2_000, hash: try hash("a"), among: labeled + [known(2, missing: true, modifiedAt: 2_000)]) == 2)
}

/// Two photos can have the same size and time. If both fingerprints are known, they decide.
@Test func aFileWithTheSameSizeAndTimeCanBeAnotherPhoto() throws {
    let (a, b) = (try hash("a"), try hash("b"))
    let labeled = known(1, missing: false, labeledHash: .some(a))
    #expect(owner(hash: a, among: [labeled]) == 1)
    #expect(owner(hash: b, among: [labeled]) == nil)
    // The thumbnail of the old photo has the key of the new one, so that needs its own item.
    let unlabeled = KnownFile(
        itemID: 1, isMissing: false, fileSize: 100, modifiedAt: 1_000, isAnnotated: false, fingerprint: a
    )
    #expect(owner(hash: b, among: [unlabeled]) == nil)
    #expect(owner(of: 100, 2_000, hash: b, among: [unlabeled]) == 1)

    let missing = known(2, missing: true, labeledHash: .some(b))
    #expect(owner(hash: a, among: [missing]) == nil)
    #expect(owner(hash: b, among: [missing]) == 2)
    #expect(owner(hash: b, among: [labeled, missing]) == 2)
    // The one with the fingerprint comes back, and not a newer one that may be another.
    #expect(owner(hash: b, among: [missing, known(3, missing: true, labeledHash: .some(nil))]) == 2)
    #expect(owner(hash: a, among: [missing, known(3, missing: true, labeledHash: .some(nil))]) == 3)
}

@Test func onlyALabeledPhotoWithAFingerprintNeedsProof() throws {
    let labeled = known(1, missing: false, labeledHash: .some(try hash("a")))
    #expect(!labeled.needsProof(ofFileModifiedAt: 1_000, hasTwin: false))
    #expect(labeled.needsProof(ofFileModifiedAt: 1_000, hasTwin: true))
    #expect(labeled.needsProof(ofFileModifiedAt: 1_001, hasTwin: false))
    let unread = known(1, missing: false, labeledHash: .some(nil))
    #expect(!unread.needsProof(ofFileModifiedAt: 1_001, hasTwin: true))
    #expect(!known(1, missing: false).needsProof(ofFileModifiedAt: 1_001, hasTwin: true))
}
