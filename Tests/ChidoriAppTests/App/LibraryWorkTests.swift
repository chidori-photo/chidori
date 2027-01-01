// No feature file: this is about how the code is built (docs/decisions/0028-state-in-small-parts.md).
import Testing
import ChidoriServices
@testable import ChidoriApp

struct LibraryWorkTests {
    private static let checkStatuses: [ChangeChecks.Status] = [.idle, .waiting, .running]

    private static func expected(_ activity: LibraryWork.Activity?, _ start: LibraryWork.Start) -> Bool {
        switch start {
        case .addRootFolder, .chooseIndexFolders, .indexJob, .checkAllFolders:
            return activity == nil
        case .checkOpenedFolder:
            return activity == nil || activity == .rescanningFolder
        case .checkChosenFolders:
            return activity != .addingRootFolder && activity != .choosingIndexFolders
        }
    }

    /// Each pair of what runs and what wants to start.
    @Test func everyPairOfRunningWorkAndStartingWork() {
        var activities: [LibraryWork.Activity?] = [nil]
        activities += LibraryWork.Activity.allCases.map(Optional.some)
        for running in activities {
            for check in Self.checkStatuses {
                var work = LibraryWork()
                if let running {
                    work.updateCheck(check)
                    let began = work.begin(running)
                    #expect(began)
                    let expectedCheck: ChangeChecks.Status = if check == .running,
                        running == .indexing || running == .rescanningFolder {
                        .waiting
                    } else {
                        check
                    }
                    #expect(work.check == expectedCheck, "running \(running) with check \(check)")
                } else {
                    work.updateCheck(check)
                    #expect(work.check == check)
                }
                for start in LibraryWork.Start.allCases {
                    #expect(work.allows(start) == Self.expected(running, start), """
                        Running \(String(describing: running)) with check \(check), starting \(start)
                        """)
                }
            }
        }
    }

    @Test func eachActivitySetsOnlyItsOwnFlagsAndEnds() {
        for activity in LibraryWork.Activity.allCases {
            var work = LibraryWork()
            let began = work.begin(activity)
            #expect(began)
            #expect(work.isAddingRootFolder == (activity == .addingRootFolder))
            #expect(work.isChoosingIndexFolders == (activity == .choosingIndexFolders))
            #expect(work.isIndexing == (activity == .indexing))
            #expect(work.isRescanning == (activity == .rescanningFolder))
            #expect(!work.isCheckingFolders && !work.isScheduledRescanning)
            let readsOrChecks = activity == .indexing || activity == .rescanningFolder
            #expect(work.isWorking(on: nil) == readsOrChecks)
            #expect(work.keepsSystemAtWork == readsOrChecks)

            work.end(activity)
            #expect(work.activity == nil)
            #expect(!work.isAddingRootFolder && !work.isChoosingIndexFolders)
            #expect(!work.isIndexing && !work.isRescanning)
        }
    }

    @Test func workThatRunsAloneRefusesAnotherActivity() {
        for first in LibraryWork.Activity.allCases {
            for second in LibraryWork.Activity.allCases {
                var work = LibraryWork()
                let began = work.begin(first)
                #expect(began)
                let secondBegan = work.begin(second)
                #expect(!secondBegan, "\(first) then \(second)")
                #expect(work.activity == first)
            }
        }
    }

    @Test func endingAnotherActivityLeavesTheRunningOne() {
        var work = LibraryWork()
        let began = work.begin(.indexing)
        #expect(began)
        work.end(.rescanningFolder)
        #expect(work.isIndexing)
    }

    /// Reading photos can take a day. macOS still hears of it, so that it isn't slowed down.
    @Test func aCheckThatOnlyReadsPhotosDoesNotTurnTheSymbol() {
        var work = LibraryWork()
        work.updateCheck(.running)
        #expect(!work.isWorking(on: .onlyReadingPhotos) && work.keepsSystemAtWork)
        // Read Them Now is a check of chosen folders.
        for check in [FolderCheck.user, .automatic, .folders("“Italy”")] {
            #expect(work.isWorking(on: check), "\(check)")
        }
        // Whatever else reads beside it still turns it.
        work.begin(.indexing)
        #expect(work.isWorking(on: .onlyReadingPhotos))
    }

    @Test func checkStatesSetFlagsWithoutRunningBesideWorkThatMakesItWait() {
        var work = LibraryWork()
        work.updateCheck(.waiting)
        #expect(work.isCheckingFolders && !work.isScheduledRescanning)
        #expect(!work.isWorking(on: .user) && work.keepsSystemAtWork)
        work.updateCheck(.running)
        #expect(work.isScheduledRescanning && work.isWorking(on: .user) && work.keepsSystemAtWork)

        for activity in [LibraryWork.Activity.indexing, .rescanningFolder] {
            var busy = LibraryWork()
            let began = busy.begin(activity)
            #expect(began)
            busy.updateCheck(.running)
            #expect(!busy.isScheduledRescanning, "\(activity)")
        }

        // Adding the root folder and choosing folders let a running check go on, as before.
        for activity in [LibraryWork.Activity.addingRootFolder, .choosingIndexFolders] {
            var work = LibraryWork()
            work.updateCheck(.running)
            let began = work.begin(activity)
            #expect(began)
            #expect(work.isScheduledRescanning, "\(activity)")
        }

        var choosing = LibraryWork()
        choosing.updateCheck(.running)
        let beganChoosing = choosing.begin(.choosingIndexFolders)
        #expect(beganChoosing)
        #expect(choosing.isScheduledRescanning)
        choosing.updateCheck(.waiting)
        #expect(!choosing.isScheduledRescanning)

        for activity in [LibraryWork.Activity.indexing, .rescanningFolder] {
            var work = LibraryWork()
            work.updateCheck(.running)
            let began = work.begin(activity)
            #expect(began)
            #expect(work.check == .waiting, "\(activity)")
        }
    }
}
