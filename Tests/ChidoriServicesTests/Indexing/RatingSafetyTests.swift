// Covers "A rating stays with its photo" and "Two different ratings are never merged" in
// features/labeling/ratings.feature, with real rescans.
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private let ratings: [Rating] = [.rejected, .stars(.three)]

private extension MoveLibrary {
    /// A library with the photo `inbox`, which has only a rating and was read right after that.
    static func rated(_ rating: Rating) async throws -> MoveLibrary {
        let library = try MoveLibrary()
        library.nas.addFolders("Library/Inbox", "Library/Archive")
        library.nas.addPhoto(inbox, "a")
        try await library.indexEverything()
        try library.rate(inbox, rating)
        await library.indexer.readFingerprints(ofItems: [try library.item(inbox).id])
        await library.indexer.waitForFingerprints()
        return library
    }

    func rate(_ path: String, _ rating: Rating) throws {
        _ = try catalog.database.setMediaItemRatings([present(path)], rating: rating)
    }

    /// Every rating with the content of the photo that is in the item's place, or nil if it is missing.
    func ratedPhotos() throws -> [Character?: Rating] {
        let rated = try allItems().filter { $0.rating != .unrated }
        return Dictionary(uniqueKeysWithValues: rated.map {
            ($0.isMissing ? nil : nas.content($0.path.displayPath), $0.rating)
        })
    }
}

@Test(arguments: ratings, [archive, "Library/Inbox/renamed.jpg"])
func aRatingFollowsAMovedPhoto(rating: Rating, place: String) async throws {
    let library = try await MoveLibrary.rated(rating)
    let id = try library.item(inbox).id
    library.nas.move(inbox, to: place)
    try await library.rescanAll()
    #expect(try library.item(place).id == id)
    #expect(try library.ratedPhotos() == ["a": rating])
}

@Test(arguments: ratings, ReplacementCheck.allCases)
func aPhotoThatReplacesARatedOneIsUnrated(rating: Rating, check: ReplacementCheck) async throws {
    let library = try await MoveLibrary.rated(rating)
    let id = try library.item(inbox).id
    library.nas.addPhoto(inbox, "b")
    try await library.run(check)
    #expect(try library.present(inbox).rating == .unrated)
    #expect(try library.missing(inbox).id == id)
    #expect(try library.ratedPhotos() == [nil: rating])
    // The photo comes back in another place.
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.item(archive).id == id)
    #expect(try library.ratedPhotos() == ["a": rating])
}

@Test(arguments: ratings, ReplacementCheck.allCases)
func aRatedPhotoThatIsBackHasItsRating(rating: Rating, check: ReplacementCheck) async throws {
    let library = try await MoveLibrary.rated(rating)
    library.nas.remove(inbox)
    try await library.run(check)
    #expect(try library.ratedPhotos() == [nil: rating])
    library.nas.addPhoto(inbox, "a")
    try await library.run(check)
    #expect(try library.ratedPhotos() == ["a": rating])
}

/// Nothing in a listing shows that photos with the same size and time changed places (#513).
@Test(arguments: ratings, [false, true])
func ratedTwinsThatSwapKeepTheirRatings(rating: Rating, isOneFolder: Bool) async throws {
    let twins = try await TwinLibrary("ab", labels: [:], isOneFolder: isOneFolder)
    let library = twins.library
    try library.rate(twins.path("a"), rating)
    await library.indexer.readFingerprints(ofItems: [try library.item(twins.path("a")).id])
    await library.indexer.waitForFingerprints()
    #expect(try library.ratedPhotos() == ["a": rating])
    twins.rearrange("ab ba")
    try await library.rescanAll()
    #expect(try library.ratedPhotos() == ["a": rating])
}

/// The user rates what they see in the place, and that is the other photo by now.
@Test(arguments: ratings)
func theFirstRatingOfATwinIsForThePhotoThatIsThere(rating: Rating) async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    twins.rearrange("ab ba")
    _ = try await user.changes.setRatings([twins.library.present(twins.path("a"))], rating: rating)
    await user.read()
    #expect(try twins.library.ratedPhotos() == ["b": rating])
    try await twins.library.rescanAll()
    #expect(try twins.library.ratedPhotos() == ["b": rating])
}

@Test func aPhotoWithAnotherRatingInItsNewPlaceStaysTwoItems() async throws {
    let library = try await MoveLibrary.rated(.stars(.two))
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    try library.rate(archive, .rejected)
    try await library.rescanAll()
    #expect(try library.ratedPhotos() == [nil: .stars(.two), "a": .rejected])
}
