// Scenarios: features/labeling/color-labels.feature, features/labeling/ratings.feature,
// features/browsing/media-item-actions.feature. Without `AppModel`.
import Testing
import ChidoriDomain
@testable import ChidoriApp

@MainActor
struct PhotosInMenuTests {
    private func menu(_ summary: PhotoSummary?, count: Int64 = 3, keywordCount: Int? = nil) -> PhotosInMenu {
        PhotosInMenu(
            MediaSelection(Set(1...count), activeID: 1), areSelected: true, clicked: nil, summary: summary,
            keywordCount: keywordCount)
    }

    @Test func aCheckMarkNeedsTheSameForAll() {
        let same = menu(PhotoSummary(labels: [.red], ratings: [.stars(.two)]))
        #expect(same.isChecked(.red) && !same.isChecked(.blue) && !same.isChecked(nil))
        #expect(same.isChecked(.stars(.two)) && !same.isChecked(.unrated))
        #expect(menu(PhotoSummary(labels: [nil])).isChecked(nil))
        let mixed = menu(PhotoSummary(labels: [.red, nil], ratings: [.rejected, .unrated]))
        #expect(!mixed.isChecked(.red) && !mixed.isChecked(nil))
        #expect(!mixed.isChecked(.rejected) && !mixed.isChecked(.unrated))
        #expect(!same.needsLabels && !same.needsRatings && !mixed.needsLabels && !mixed.needsRatings)
    }

    /// Those that aren't loaded can have another one.
    @Test func whatIsTrueOfTheLoadedPhotosAloneIsNotChecked() {
        let photos = menu(PhotoSummary(labels: [.red], ratings: [.rejected], isComplete: false))
        #expect(photos.needsLabels && photos.needsRatings)
        #expect(!photos.isChecked(.red) && !photos.isChecked(.rejected))
        photos.show(labels: [.red], ratings: [.rejected, .unrated])
        #expect(photos.isChecked(.red) && !photos.isChecked(.rejected))
    }

    /// Reading the labels of 100,000 photos takes time, so it happens only if it can matter.
    @Test func twoDifferentOnesAreEnoughToKnow() {
        let labels = menu(PhotoSummary(labels: [.red, .blue], ratings: [.unrated], isComplete: false))
        #expect(!labels.needsLabels && labels.needsRatings)
        let ratings = menu(PhotoSummary(labels: [.red], ratings: [.unrated, .rejected], isComplete: false))
        #expect(ratings.needsLabels && !ratings.needsRatings)
    }

    @Test func withoutAnAnswerNothingChanges() {
        let photos = menu(PhotoSummary(labels: [.red, .blue], ratings: [.rejected], isComplete: false))
        photos.show(labels: nil, ratings: nil)
        #expect(!photos.isChecked(.rejected))
        photos.show(labels: nil, ratings: [.rejected])
        #expect(photos.isChecked(.rejected) && !photos.isChecked(nil))

        // Only the labels were asked for. One of these files still has a rating to remove.
        let files = menu(
            PhotoSummary(labels: [nil], ratings: [.stars(.two), .rejected], isComplete: false), keywordCount: 0)
        files.show(labels: [nil], ratings: nil)
        #expect(files.canBeRated)
    }

    /// The title must never have a wrong number.
    @Test func theNumberForKeywordsIsKnownOrLeftOut() {
        #expect(menu(PhotoSummary(countWithoutKeywords: 1)).keywordCount == 2)
        #expect(menu(PhotoSummary(countWithoutKeywords: 1, isComplete: false)).keywordCount == nil)
        #expect(menu(PhotoSummary(countWithoutKeywords: 1, isComplete: false), keywordCount: 1).keywordCount == 1)
    }

    @Test func aboutTooManyNothingIsSaidOrAsked() {
        let photos = menu(nil, keywordCount: 3)
        #expect(photos.keywordCount == nil && photos.canBeRated)
        #expect(!photos.needsLabels && !photos.needsRatings)
        #expect(!photos.isChecked(nil) && !photos.isChecked(.unrated))
    }

    /// A file that chidori can't show can have a rating from before, which can only be removed.
    @Test func onlyFilesWithoutARatingCannotBeRated() {
        #expect(!menu(PhotoSummary(labels: [nil], countWithoutKeywords: 3)).canBeRated)
        #expect(menu(PhotoSummary(labels: [nil], ratings: [.stars(.one)], countWithoutKeywords: 3)).canBeRated)
        #expect(menu(PhotoSummary(labels: [nil], countWithoutKeywords: 2)).canBeRated)
    }

    @Test func voiceOverNamesThePhotoOnceItsDetailsAreThere() throws {
        let photo = try MediaItem(
            id: 1, volumeID: 1, folderID: 1, kind: .photo, path: try RelativePath("Library/beach.jpg"),
            metadata: .photo(try PhotoMetadata()), fileSize: 1, modifiedAt: 1, dateAdded: 1,
            contentFingerprint: nil)
        func announcement(_ clicked: MediaItem?) -> String {
            PhotosInMenu(MediaSelection(1), areSelected: false, clicked: clicked, summary: nil).announcement
        }
        #expect(announcement(photo) == "Menu for beach.jpg, which isn't selected")
        #expect(announcement(nil) == "Menu for a photo that isn't selected")
    }
}
