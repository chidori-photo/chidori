// Rule: I can dismiss every message in features/browsing/library-window.feature. Without `AppModel`.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

@MainActor
struct ProblemStateTests {
    /// As when a library load finds that the folder 7 still says this.
    private func load(_ problems: ProblemState, _ message: FolderMessage?, failedAt: Int64? = nil) {
        problems.update(failureTimes: failedAt.map { [7: $0] } ?? [:]) { $0 == 7 ? message : nil }
    }

    @Test func aDismissedMessageStaysAwayWhileItIsTrue() {
        let problems = ProblemState()
        load(problems, .timedOut, failedAt: 100)
        #expect(!problems.isDismissed(.timedOut, of: 7))
        problems.dismiss(.timedOut, of: 7)
        #expect(problems.isDismissed(.timedOut, of: 7))
        #expect(!problems.isDismissed(.timedOut, of: 8), "another folder")
        #expect(!problems.isDismissed(.permissionDenied, of: 7), "another reason")
        load(problems, .timedOut, failedAt: 100)
        #expect(problems.isDismissed(.timedOut, of: 7))
    }

    /// The window may not see that it was tried in between.
    @Test func theSameFailureAtAnotherTimeIsNew() {
        let problems = ProblemState()
        load(problems, .timedOut, failedAt: 100)
        problems.dismiss(.timedOut, of: 7)
        load(problems, .timedOut, failedAt: 200)
        #expect(!problems.isDismissed(.timedOut, of: 7))
        problems.dismiss(.timedOut, of: 7)
        #expect(problems.isDismissed(.timedOut, of: 7))
    }

    /// Whatever the clock says, such as after it was set back.
    @Test func whatWasOverInBetweenIsNew() {
        let problems = ProblemState()
        for message in [FolderMessage.missing, .mayHaveChanged, .timedOut] {
            load(problems, message)
            problems.dismiss(message, of: 7)
            load(problems, message)
            #expect(problems.isDismissed(message, of: 7))
            load(problems, nil)
            load(problems, message)
            #expect(!problems.isDismissed(message, of: 7), "\(message)")
        }
    }

    /// While indexing runs, the list of folders can be older than what the window shows.
    @Test func anOldListOfFoldersEndsNoDismissal() {
        let problems = ProblemState()
        problems.dismiss(.indexing, of: 7)
        problems.update(failureTimes: [:], message: nil)
        #expect(problems.isDismissed(.indexing, of: 7))
    }

    @Test func dismissalsOutlastChidori() throws {
        let name = "chidori-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func open(_ catalog: UInt64) -> ProblemState {
            let problems = ProblemState(defaults: defaults)
            problems.open(catalog: catalog)
            return problems
        }
        let first = open(1)
        load(first, .timedOut, failedAt: 100)
        first.dismiss(.timedOut, of: 7)

        // Nobody knows the time anymore, but nothing has tried the folder since.
        let second = open(1)
        #expect(second.isDismissed(.timedOut, of: 7), "before the library is loaded")
        load(second, .timedOut)
        #expect(second.isDismissed(.timedOut, of: 7))
        load(second, .timedOut, failedAt: 200)
        #expect(!second.isDismissed(.timedOut, of: 7))

        #expect(!open(1).isDismissed(.timedOut, of: 7), "nor after the next launch")

        // There, the folder 7 is another one.
        second.dismiss(.timedOut, of: 7)
        #expect(!open(2).isDismissed(.timedOut, of: 7), "in a new or restored catalog")
        #expect(open(1).isDismissed(.timedOut, of: 7))
    }

    @Test func eachStateOfAFolderHasAMessageOfItsOwn() throws {
        func message(
            _ state: IndexState, _ failure: FolderFailure? = nil, isMissing: Bool = false, isToBeFound: Bool = false
        ) throws -> FolderMessage? {
            FolderMessage(try Folder(
                id: 7, volumeID: 1, parentID: 1, path: try RelativePath("Library/A"), indexState: state,
                lastCheckedAt: state == .indexed ? 1 : nil, failure: failure, isMissing: isMissing
            ), isToBeFound: isToBeFound)
        }
        #expect(try message(.indexed) == nil)
        #expect(try message(.notIndexed) == .notIndexed)
        #expect(try message(.notIndexed, isToBeFound: true) == .indexing)
        #expect(try message(.indexing) == .indexing)
        #expect(try message(.stale) == .mayHaveChanged)
        #expect(try message(.stale, .timedOut) == .timedOut)
        #expect(try message(.notIndexed, .permissionDenied) == .permissionDenied)
        #expect(try message(.stale, .unreadable) == .unreadable)
        #expect(try message(.stale, .unreadable, isMissing: true) == .missing)
    }
}
