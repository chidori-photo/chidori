// Covers what a check or index job does with one file in features/indexing/missing-files-and-folders.feature,
// features/indexing/folder-rescan.feature and features/labeling/labels-and-moves.feature.
import Testing
import ChidoriDomain

private func hash(_ digit: Character) throws -> ContentFingerprint {
    try ContentFingerprint(fileSize: 100, sha256: String(repeating: digit, count: 64))
}

/// An item whose file has 100 bytes and was changed at 5 s.
private func item(
    _ id: Int64 = 1, _ hash: ContentFingerprint? = nil, isLabeled: Bool = false, isMissing: Bool = false,
    isProvisional: Bool = false, metadata: TechnicalMetadata? = nil, modifiedAt: Int64 = 5_000
) throws -> MediaItem {
    let metadata = try metadata ?? .photo(PhotoMetadata(width: 1))
    return try MediaItem(
        id: id, volumeID: 1, folderID: 1, kind: metadata.kind, path: RelativePath("Library/a.jpg"), metadata: metadata,
        fileSize: 100, modifiedAt: modifiedAt, dateAdded: 1, contentFingerprint: hash, isMissing: isMissing,
        isProvisional: isProvisional, colorLabel: isLabeled ? .red : nil
    )
}

private func listed(_ name: String = "a.jpg", otherName: String? = nil, at modifiedAt: Int64 = 5_000) throws -> ListedFile {
    ListedFile(path: try RelativePath("Library/\(name)"), otherName: otherName, fileSize: 100, modifiedAt: modifiedAt)
}

private func decide(
    at modifiedAt: Int64 = 5_000, among items: [MediaItem], missingIDsWithTwins: Set<Int64> = []
) throws -> FileDecision {
    FileDecision(about: try listed(at: modifiedAt), among: items, missingIDsWithTwins: missingIDsWithTwins)
}

private func read(_ media: TechnicalMetadata? = nil, _ hash: ContentFingerprint? = nil) -> FileReading {
    var reading = FileReading()
    reading.media = media
    reading.fingerprint = hash
    return reading
}

// MARK: - What to read

/// What the catalog has in the place of a file, and what is read then.
private struct ReadCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var items: [MediaItem] = []
    /// The time of the file. The items have 5,000.
    var modifiedAt: Int64 = 5_000
    var hasTwin = false
    /// Whether a scheduled check reads the details, and whether opening the folder does.
    let media: (scheduled: Bool, opened: Bool)
    let fingerprint: (scheduled: FileDecision.FingerprintRead, opened: FileDecision.FingerprintRead)

    static func all() throws -> [ReadCase] {
        let a = try hash("a")
        return [
            ReadCase(testDescription: "new",
                     media: (true, true), fingerprint: (.ifLimitAllows, .no)),
            ReadCase(testDescription: "unchanged", items: [try item(1, a)],
                     media: (false, false), fingerprint: (.no, .no)),
            ReadCase(testDescription: "unchanged, without a fingerprint", items: [try item()],
                     media: (false, false), fingerprint: (.no, .no)),
            ReadCase(testDescription: "unchanged, unsupported", items: [try item(1, a, metadata: .unsupported)],
                     media: (true, false), fingerprint: (.no, .no)),
            ReadCase(testDescription: "nearly the same time", items: [try item(1, a)], modifiedAt: 5_400,
                     media: (false, false), fingerprint: (.no, .no)),
            ReadCase(testDescription: "changed", items: [try item(1, a)], modifiedAt: 9_000,
                     media: (true, true), fingerprint: (.ifLimitAllows, .no)),
            ReadCase(testDescription: "labeled, unchanged", items: [try item(1, a, isLabeled: true)],
                     media: (false, false), fingerprint: (.no, .no)),
            ReadCase(testDescription: "labeled, without a fingerprint", items: [try item(isLabeled: true)],
                     media: (false, false), fingerprint: (.no, .no)),
            ReadCase(testDescription: "labeled, nearly the same time",
                     items: [try item(1, a, isLabeled: true)], modifiedAt: 5_400,
                     media: (false, false), fingerprint: (.required, .required)),
            ReadCase(testDescription: "labeled, nearly the same time, without a fingerprint",
                     items: [try item(isLabeled: true)], modifiedAt: 5_400,
                     media: (false, false), fingerprint: (.ifLimitAllows, .no)),
            ReadCase(testDescription: "labeled, changed", items: [try item(1, a, isLabeled: true)], modifiedAt: 9_000,
                     media: (true, true), fingerprint: (.required, .required)),
            ReadCase(testDescription: "labeled, changed, without a fingerprint",
                     items: [try item(isLabeled: true)], modifiedAt: 9_000,
                     media: (true, true), fingerprint: (.ifLimitAllows, .no)),
            ReadCase(testDescription: "back", items: [try item(1, a, isMissing: true)],
                     media: (true, true), fingerprint: (.no, .no)),
            ReadCase(testDescription: "back, without a fingerprint", items: [try item(isMissing: true)],
                     media: (true, true), fingerprint: (.ifLimitAllows, .no)),
            ReadCase(testDescription: "back, labeled", items: [try item(1, a, isLabeled: true, isMissing: true)],
                     media: (true, true), fingerprint: (.no, .no)),
            ReadCase(testDescription: "back, labeled, with a twin",
                     items: [try item(1, a, isLabeled: true, isMissing: true)], hasTwin: true,
                     media: (true, true), fingerprint: (.required, .required)),
            ReadCase(testDescription: "another than the missing one",
                     items: [try item(1, a, isLabeled: true, isMissing: true)], modifiedAt: 9_000,
                     media: (true, true), fingerprint: (.ifLimitAllows, .no)),
        ]
    }
}

@Test(arguments: try ReadCase.all())
private func onlyWhatIsNeededIsRead(_ file: ReadCase) throws {
    let decision = try decide(at: file.modifiedAt, among: file.items, missingIDsWithTwins: file.hasTwin ? [1] : [])
    #expect(decision.readsMedia(isScheduled: true) == file.media.scheduled)
    #expect(decision.readsMedia(isScheduled: false) == file.media.opened)
    func read(isHashing: Bool, hasFailed: Bool = false) -> FileDecision.FingerprintRead {
        decision.fingerprintRead(isHashing: isHashing, twinIDsToRead: [], hasFailed: hasFailed)
    }
    #expect(read(isHashing: true) == file.fingerprint.scheduled)
    #expect(read(isHashing: false) == file.fingerprint.opened)
    // What couldn't be read before isn't tried again.
    #expect(read(isHashing: true, hasFailed: true) == .no)
    #expect(read(isHashing: false, hasFailed: true) == .no)
    // An index job reads only what can't wait.
    #expect(decision.needsFingerprint == (file.fingerprint.opened == .required))
}

@Test func aTwinIsReadOnceMoreByAScheduledCheck() throws {
    func read(_ decision: FileDecision, isHashing: Bool = true, hasFailed: Bool = false) -> FileDecision.FingerprintRead {
        decision.fingerprintRead(isHashing: isHashing, twinIDsToRead: [1], hasFailed: hasFailed)
    }
    let twin = try item(1, hash("a"), isLabeled: true)
    #expect(try read(decide(among: [twin])) == .ifLimitAllows)
    #expect(try read(decide(among: [twin]), hasFailed: true) == .ifLimitAllows)
    #expect(try read(decide(among: [twin]), isHashing: false) == .no)
    // If its time differs, that is the better reason.
    #expect(try read(decide(at: 5_400, among: [twin])) == .required)
    #expect(try read(decide(among: [item(1, hash("a"), isMissing: true)])) == .no)
    #expect(try read(decide(among: [item(2, hash("a"), isLabeled: true)])) == .no)
}

// MARK: - What comes of it

private struct OutcomeCase: Sendable, CustomTestStringConvertible {
    struct Expected: Equatable {
        var owner: Int64?
        var displaced: Int64?
        var isNewFile = false
        var isUpdated = false
        var isSaved = false
    }

    let testDescription: String
    let items: [MediaItem]
    let file: ListedFile
    /// Whether the missing one has a twin in the catalog.
    let hasTwin: Bool
    let reading: FileReading
    /// Nil if the file is left out.
    let expected: Expected?

    init(
        _ description: String, _ items: [MediaItem], at modifiedAt: Int64 = 5_000, name: String = "a.jpg",
        otherName: String? = nil, hasTwin: Bool = false, _ reading: FileReading, _ expected: Expected?
    ) throws {
        testDescription = description
        self.items = items
        file = try listed(name, otherName: otherName, at: modifiedAt)
        self.hasTwin = hasTwin
        self.reading = reading
        self.expected = expected
    }

    static func all() throws -> [OutcomeCase] {
        let (a, b) = (try hash("a"), try hash("b"))
        let photo = TechnicalMetadata.photo(try PhotoMetadata(width: 2))
        let labeled = try item(1, a, isLabeled: true)
        let new = Expected(isNewFile: true, isUpdated: true, isSaved: true)
        let nothing = Expected(owner: 1)
        let onlyDetails = Expected(owner: 1, isSaved: true)
        let updated = Expected(owner: 1, isUpdated: true, isSaved: true)
        let otherFile = Expected(owner: 1, isNewFile: true, isUpdated: true, isSaved: true)
        let displaced = Expected(displaced: 1, isNewFile: true, isUpdated: true, isSaved: true)
        return [
            try OutcomeCase("new", [], read(photo, a), new),
            try OutcomeCase("new, can't be read", [], read(.unsupported), new),
            try OutcomeCase("unchanged", [item(1, a)], read(), nothing),
            try OutcomeCase("changed, can't be read", [item(1, a)], at: 9_000, read(.unsupported), otherFile),
            try OutcomeCase("got its fingerprint", [item(isLabeled: true)], read(nil, a), onlyDetails),
            try OutcomeCase("still can't be read", [item(metadata: .unsupported)], read(.unsupported), nothing),
            try OutcomeCase("can be read now", [item(metadata: .unsupported)], read(photo), updated),
            try OutcomeCase("spelled differently", [item(1, a)], name: "A.jpg", read(), updated),
            try OutcomeCase("has a second name now", [item(1, a)], otherName: "A.jpg", read(), updated),
            try OutcomeCase("changed", [item(1, a)], at: 9_000, read(photo, b), otherFile),
            // A twin of an unlabeled photo needs its own item, because the thumbnails have the same key.
            try OutcomeCase("a twin is there", [item(1, a)], read(photo, b), new),
            try OutcomeCase("labeled, a twin is there", [labeled], read(photo, b), displaced),
            try OutcomeCase("labeled, the same photo", [labeled], read(nil, a), nothing),
            try OutcomeCase("labeled, replaced", [labeled], at: 9_000, read(photo, b), displaced),
            try OutcomeCase("labeled, replaced by one that can't be read", [labeled], at: 9_000,
                            read(.unsupported), displaced),
            try OutcomeCase("labeled, only its time changed", [labeled], at: 9_000, read(photo, a), otherFile),
            try OutcomeCase("labeled, nearly the same time", [labeled], at: 5_400, read(nil, a), onlyDetails),
            try OutcomeCase("labeled, nearly the same time, can't be read", [labeled], at: 5_400, read(), nil),
            try OutcomeCase("back", [item(1, a, isMissing: true)], read(photo), updated),
            try OutcomeCase("back, but may be a twin", [item(1, a, isLabeled: true, isMissing: true)],
                            hasTwin: true, read(photo), nil),
            try OutcomeCase("a twin of the missing one", [item(1, a, isLabeled: true, isMissing: true)],
                            hasTwin: true, read(photo, b), new),
            try OutcomeCase("another than the missing one", [item(1, a, isMissing: true)], at: 9_000,
                            read(photo, b), new),
            try OutcomeCase("back in the place of a labeled one",
                            [item(1, a, isMissing: true), item(2, b, isLabeled: true, modifiedAt: 9_000)],
                            read(photo, a), Expected(owner: 1, displaced: 2, isUpdated: true, isSaved: true)),
            try OutcomeCase("back in the place of an unlabeled one",
                            [item(1, a, isMissing: true), item(2, b, modifiedAt: 9_000)], read(photo, a), updated),
        ]
    }
}

@Test(arguments: try OutcomeCase.all())
private func aFileBelongsToTheItemOfItsPhoto(_ file: OutcomeCase) {
    let decision = FileDecision(about: file.file, among: file.items, missingIDsWithTwins: file.hasTwin ? [1] : [])
    let outcome = decision.outcome(of: file.reading).map {
        OutcomeCase.Expected(
            owner: $0.owner?.id, displaced: $0.displaced?.id,
            isNewFile: $0.isNewFile, isUpdated: $0.isUpdated, isSaved: $0.isSaved
        )
    }
    #expect(outcome == file.expected)
}

@Test func onlyAnotherPhotoInAnUnchangedPlaceNeedsItsDetailsToo() throws {
    let (a, b) = (try hash("a"), try hash("b"))
    let known = try decide(among: [item(1, a)])
    #expect(known.itemReplacedUnnoticed(by: read(nil, b))?.id == 1)
    #expect(known.itemReplacedUnnoticed(by: read(nil, a)) == nil)
    #expect(known.itemReplacedUnnoticed(by: read()) == nil)
    // Its details were read before the fingerprint, so they are of the same file.
    #expect(known.itemReplacedUnnoticed(by: read(.unsupported, b)) == nil)
    #expect(try decide(among: [item()]).itemReplacedUnnoticed(by: read(nil, b)) == nil)
    #expect(try decide(at: 9_000, among: [item(1, a)]).itemReplacedUnnoticed(by: read(nil, b)) == nil)
    #expect(try decide(among: [item(1, a, isMissing: true)]).itemReplacedUnnoticed(by: read(nil, b)) == nil)
}

@Test func aTwinIsDoneOnceItWasReadOrAnotherFileIsThere() throws {
    #expect(try decide(among: [item()]).doneTwinID(readsFingerprint: true) == 1)
    #expect(try decide(among: [item()]).doneTwinID(readsFingerprint: false) == nil)
    #expect(try decide(at: 9_000, among: [item()]).doneTwinID(readsFingerprint: false) == 1)
    #expect(try decide(among: [item(isMissing: true)]).doneTwinID(readsFingerprint: true) == nil)
}

// MARK: - What is saved

private func draft(
    of file: ListedFile? = nil, _ reading: FileReading, for owner: MediaItem? = nil
) throws -> MediaItemDraft {
    let folder = try Folder(
        id: 7, volumeID: 3, parentID: 1, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 1
    )
    return try MediaItemDraft(file ?? listed(), as: reading, owner: owner, in: folder, dateAdded: 8)
}

/// Scenario: Nothing is there inside a missing folder. The catalog refuses it too
/// (`MissingFolderContractTests`).
@Test func aDraftForAListedFileIsRefusedWhenItsFolderIsMissing() throws {
    var missing = try Folder(
        id: 7, volumeID: 3, parentID: 1, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 1
    )
    try missing.markMissing(hasItems: true)
    #expect(throws: CatalogError.folderMissing(missing.id)) {
        _ = try MediaItemDraft(listed(), as: read(), owner: nil, in: missing, dateAdded: 8)
    }
}

@Test func aNewFileIsSavedAsItWasListedAndRead() throws {
    let (photo, a) = (TechnicalMetadata.photo(try PhotoMetadata(width: 2)), try hash("a"))
    #expect(try draft(of: listed(otherName: "A.jpg"), read(photo, a)) == MediaItemDraft(
        volumeID: 3, folderID: 7, kind: .photo, path: RelativePath("Library/a.jpg"), metadata: photo, fileSize: 100,
        modifiedAt: 5_000, dateAdded: 8, contentFingerprint: a, isProvisional: true, otherName: "A.jpg"
    ))
    #expect(try draft(read()).metadata == .unsupported)
}

/// A time that differs by less than a second is saved once the photo is known to be the labeled one.
@Test func onlyALabeledPhotoThatWasReadTakesOverNearlyTheSameTime() throws {
    let file = try listed(at: 5_400)
    let a = try hash("a")
    #expect(try draft(of: file, read(nil, a), for: item(1, a, isLabeled: true)).modifiedAt == 5_400)
    #expect(try draft(of: file, read(), for: item(isLabeled: true)).modifiedAt == 5_000)
    #expect(try draft(of: file, read(nil, a), for: item(1, a)).modifiedAt == 5_000)
    #expect(try draft(of: listed(at: 9_000), read(nil, a), for: item(1, a)).modifiedAt == 9_000)
}

@Test(arguments: [true, false])
func onlyAnItemThatKeepsItsPhotoKeepsItsMark(isProvisional: Bool) throws {
    let changed = try listed(at: 9_000)
    #expect(try draft(read(), for: item(isProvisional: isProvisional)).isProvisional == isProvisional)
    #expect(try draft(of: changed, read(), for: item(isLabeled: true, isProvisional: isProvisional)).isProvisional
            == isProvisional)
    #expect(try draft(of: changed, read(), for: item(isProvisional: isProvisional)).isProvisional)
}

@Test func withoutFFprobeOnlyAnUnchangedVideoKeepsItsDetails() throws {
    let video = TechnicalMetadata.video(try VideoMetadata(width: 1))
    var unread = read(.unsupported)
    unread.lacksFFprobe = true
    #expect(try draft(unread, for: item(metadata: video)).metadata == video)
    #expect(try draft(of: listed(at: 9_000), unread, for: item(metadata: video)).metadata == .unsupported)
    // One that can't be read for another reason doesn't, and one that wasn't read does.
    #expect(try draft(read(.unsupported), for: item(metadata: video)).metadata == .unsupported)
    #expect(try draft(read(), for: item(metadata: video)).metadata == video)
}
