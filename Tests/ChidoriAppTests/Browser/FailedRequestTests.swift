// No feature file: what the window says after a request that came to nothing, decided without a window.
// The scenarios are in features/browsing, and OpeningFolderTests.swift has what the user sees.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private struct ReadError: Error {}

private let byName = OrderChoice(sortOrder: .filename, shuffleSettings: .uniform, showsSubfolders: false)
private func choice(_ order: FolderSortOrder, subfolders: Bool = false) -> OrderChoice {
    var choice = byName
    (choice.sortOrder, choice.showsSubfolders) = (order, subfolders)
    return choice
}

/// Folder 2 is what the user asked for. Folder 1 or nothing is shown until then, or folder 2 itself.
private func request(
    _ choice: OrderChoice, for source: PhotoSource = .folder(2), after error: any Error = ReadError(),
    shown: PhotoSource?, in shownChoice: OrderChoice = byName, showsEarlierChoice: Bool = false
) -> FailedRequest {
    FailedRequest(
        source: source, choice: choice, error: error, shown: shown, shownChoice: shownChoice,
        showsEarlierChoice: showsEarlierChoice)
}

struct FailedRequestTests {
    @Test(arguments: [nil, .folder(1), .folder(2), .collection(3)] as [PhotoSource?])
    func cancelingSaysNothing(shown: PhotoSource?) {
        for source in [PhotoSource.folder(2), .collection(3)] {
            for choice in [byName, choice(.random)] {
                let failed = request(choice, for: source, after: CancellationError(), shown: shown)
                #expect(failed.message == nil)
                #expect(!failed.isSaidAfterLoad)
            }
        }
    }

    @Test(arguments: [
        (choice(.random), false, .order(.notChanged(.shuffling))),
        (choice(.dateAdded), false, .order(.notChanged(.sorting))),
        (choice(.random), true, .order(.earlierChoiceShown(.shuffling))),
        // It is in this order already, so only the folder can be the problem.
        (byName, false, .folder(.loadFailed)),
    ] as [(OrderChoice, Bool, FailedRequest.Message)])
    func theOpenFolderStaysAsItWas(choice: OrderChoice, showsEarlierChoice: Bool, message: FailedRequest.Message) {
        let failed = request(choice, shown: .folder(2), showsEarlierChoice: showsEarlierChoice)
        #expect(failed.message == message)
        #expect(!failed.isSaidAfterLoad)
    }

    @Test func aFolderInAnotherOrderThatDoesNotOpenNamesTheOrder() {
        #expect(request(choice(.random), shown: .folder(1)).message == .order(.notOpened(.shuffling)))
        #expect(request(choice(.filename, subfolders: true), shown: .folder(1)).message == .order(.notOpened(.sorting)))
        #expect(request(choice(.dateAdded), shown: .folder(1)).message == .order(.plainFolderNotOpened))
        // Even if the one from before is shown in the same order, because it had to be worked out.
        let shuffled = request(choice(.random), shown: .folder(1), in: choice(.random))
        #expect(shuffled.message == .order(.notOpened(.shuffling)))
        #expect(!shuffled.isSaidAfterLoad)
    }

    @Test func aFolderInTheSameOrderIsNamedAfterTheOneFromBeforeWasRead() {
        let failed = request(byName, shown: .folder(1))
        #expect(failed.message == nil)
        #expect(failed.isSaidAfterLoad)
    }

    @Test func theFirstFolderIsShownInAnOrderThatNeedsNoSession() {
        #expect(choice(.random, subfolders: true).withoutSession == byName)
        #expect(choice(.dateAdded, subfolders: true).withoutSession == choice(.dateAdded))
        let shuffled = choice(.random)
        #expect(request(shuffled, shown: nil, in: shuffled).message == .order(.shownAlone(.shuffling)))
        let withSubfolders = choice(.dateAdded, subfolders: true)
        #expect(request(withSubfolders, shown: nil, in: withSubfolders).message == .order(.shownAlone(.sorting)))
        #expect(request(choice(.dateAdded), shown: nil, in: shuffled).message == .order(.plainFolderInAnotherOrder))
        // That is what the window tries now, so nothing is said yet.
        #expect(request(byName, shown: nil, in: shuffled).message == nil)
    }

    @Test func aFolderThatIsGoneIsCalledThatWhateverItsOrder() {
        let gone = CatalogError.folderNotFound(2)
        for choice in [byName, choice(.random)] {
            #expect(request(choice, after: gone, shown: .folder(1)).message == .folder(.folderNotFound))
            #expect(request(choice, after: gone, shown: nil).message == .folder(.folderNotFound))
            #expect(!request(choice, after: gone, shown: .folder(1)).isSaidAfterLoad)
        }
        #expect(request(byName, after: gone, shown: .folder(2)).message == .folder(.folderNotFound))
        #expect(request(choice(.random), after: gone, shown: .folder(2)).message == .order(.folderNotFound))
    }

    @Test func aSmartCollectionSaysWhatIsWrongWithIt() {
        let gone = CatalogError.smartCollectionNotFound(3)
        for shown in [nil, .folder(1), .collection(3)] as [PhotoSource?] {
            #expect(request(byName, for: .collection(3), after: gone, shown: shown).message == .collection(3, .gone))
        }
        // The folder is one that its rules name, not one that was to open.
        #expect(request(byName, for: .collection(3), after: CatalogError.folderNotFound(9), shown: nil).message
            == .collection(3, .targetsDeleted([.folder(9)], of: nil)))
        // Trying again may help. If it is open, only its order didn't change.
        #expect(request(byName, for: .collection(3), shown: .folder(1)).message == .collection(3, nil))
        #expect(request(byName, for: .collection(3), shown: .collection(3)).message == .order(.notChanged(.sorting)))
    }
}
