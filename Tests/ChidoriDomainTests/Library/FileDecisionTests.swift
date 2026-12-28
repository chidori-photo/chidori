// Covers features/indexing/missing-files-and-folders.feature and features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain

private func hash(_ digit: Character) throws -> ContentFingerprint {
    try ContentFingerprint(fileSize: 100, sha256: String(repeating: digit, count: 64))
}

/// An item whose file has 100 bytes and was changed at 5 s.
private func item(
    _ id: Int64 = 1, _ hash: ContentFingerprint? = nil, isLabeled: Bool = false, isMissing: Bool = false,
    metadata: TechnicalMetadata? = nil
) throws -> MediaItem {
    let metadata = try metadata ?? .photo(PhotoMetadata(width: 1))
    return try MediaItem(
        id: id, volumeID: 1, folderID: 1, kind: metadata.kind, path: RelativePath("Library/a.jpg"), metadata: metadata,
        fileSize: 100, modifiedAt: 5_000, dateAdded: 1, contentFingerprint: hash, isMissing: isMissing,
        colorLabel: isLabeled ? .red : nil
    )
}

/// Decides about the file `a.jpg` with 100 bytes.
private func decide(
    at modifiedAt: Int64 = 5_000, among items: [MediaItem], missingIDsWithTwins: Set<Int64> = []
) throws -> FileDecision {
    let file = ListedFile(
        path: try RelativePath("Library/a.jpg"), otherName: nil, fileSize: 100, modifiedAt: modifiedAt
    )
    return FileDecision(about: file, among: items, missingIDsWithTwins: missingIDsWithTwins)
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
                     media: (false, false), fingerprint: (.ifLimitAllows, .no)),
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
