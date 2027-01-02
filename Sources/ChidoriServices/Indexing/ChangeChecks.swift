import ChidoriDomain
import Synchronization

/// Runs the checks for changes, and starts those that are due (decision 0017).
///
/// The rules about this are here, in an actor, and not in the app model. So nobody
/// else has to remember how a check ended, reading the catalog never blocks the
/// window, and tests can check the rules without one.
///
/// There is never more than one check that reads, and never one next to an index job or the
/// rescan of a folder that the user opened. So whoever does such work says so with
/// `during`. A check that is running then makes way: its rescan ends early, and what
/// is left of it goes on once the work is done.
///
/// A check of folders that the user chose goes first (issue #637). It is the only one that can
/// begin while there is another check, which makes way for it as for other work and then goes on.
/// If other work is going on, it waits and comes next. How it ends says nothing about when all
/// folders are due.
///
/// Reading the photos that a check left takes hours, and nobody has asked for it. So it is a check
/// too, but every other one and all other work goes first.
///
/// An actor runs one piece of code at a time, but only between `await`s. Whatever
/// must not come in between, such as looking for other work and starting a rescan,
/// has none inside.
///
/// It lives as long as chidori is open. What it remembers isn't saved, because the
/// catalog has the time of the last scheduled rescan. After a restart, a check that
/// was cut short or given up is due again if that time says so.
public actor ChangeChecks {
    /// What a check never runs next to.
    public enum Work: Sendable {
        /// The rescan of a folder that the user opened. What a check has found is shown
        /// only after it, because it is what the user waits for.
        case openedFolder
        /// Index work that the user asked for.
        case usersIndexJob
        /// An index job that starts by itself. It isn't worth interrupting a check, unless that
        /// only reads photos.
        case automaticIndexJob
        /// The user chooses folders to index. A check that is running goes on, because
        /// they may cancel.
        case choosingFolders
    }

    public enum Status: Sendable {
        case idle
        /// A check has made way or ends, but doesn't rescan anything now.
        case waiting
        case running
    }

    /// How a check ended.
    public enum End: Sendable {
        /// It looked at all of its folders, or read the photos that were left. Some can still
        /// have no fingerprint because of the hashing limit.
        case gotThrough
        /// The user stopped it, or its caller was canceled, for example by quitting.
        case stopped
        /// The NAS went away.
        case lostVolume(any Error)
        /// It failed in a way that trying again soon wouldn't help. If only ffprobe was
        /// missing, it got through, and its videos wait for the next check.
        case failed(any Error)
    }

    /// What a check tells while it runs. The check waits until each one was handled, and
    /// so may work that it makes way for. So handling one must not wait for such work.
    public enum Event: Sendable {
        /// Comes before all others. A check that doesn't look for changes only reads photos
        /// that have no fingerprint yet (`ScheduledRescan`).
        case started(isAutomatic: Bool, looksForChanges: Bool)
        /// The same for a check of chosen folders (`folderIDs`). It can still have to wait. A check
        /// of all folders that makes way for it says nothing more until it goes on.
        case startedFolders(isAutomatic: Bool)
        /// `status` may have changed. That can also come with any other event.
        case statusChanged
        /// Something to show. It can come several times. After a failure, what wasn't
        /// told yet is left out, because everything has to be read again then. Only what a
        /// check without ffprobe found comes right before its end, and so do the items with new
        /// pictures and the renamed folders after any failure, because reading everything again doesn't show those.
        case found(FoundChanges)
        case ended(End)
        /// What a check of chosen folders found, if it looked at all of them. Comes after it is over,
        /// right before `over`.
        case checkedFolders(FolderCheckReport)
        /// Comes last. The check is over for good, so other work may start. The user may
        /// have stopped it since `ended`.
        case over(End)
    }

    /// How long a check that made way waits at least, and one that reached its hashing limit before the rest
    /// is read.
    public static let pauseLength = Duration.seconds(2)
    /// How many pauses it waits for the user to stop opening folders.
    static let maxPausesForClicks = 10

    private let store: any CatalogStore
    private let indexer: CatalogIndexer
    private let clock: any CatalogClock
    private let hashingLimit: Int
    private let pauseBeforeContinuing: @Sendable () async throws -> Void
    private let report: @Sendable (Event) async -> Void

    /// How the last check of all folders ended.
    private var lastEnd = RescanSchedule.LastEnd.notYet
    /// When the last daily check finished. The catalog knows only of those that were complete.
    private var lastDailyAt: Int64?
    /// Whether the user stopped reading photos, or it failed, since the last check of all folders.
    private var isReadingGivenUp = false
    /// The last check that got through or lost the volume. The next one goes on from there,
    /// unless a new check of all folders begins, which tries everything again.
    private var last: ScheduledRescan?
    /// Whether `last` only reads photos and lost the volume. It may just have matching left to do.
    private var isReadingCutShort = false

    /// The whole check, from its start until it has ended for good. Canceling it ends it.
    ///
    /// `didSet` runs after every change.
    private var check: Task<End, Never>? {
        didSet { updateStatus() }
    }
    /// Whether `check` looks at no folder, and only reads photos.
    private var isOnlyReading = false
    /// Whether a check of the user's waits until `check` has made room for it.
    private var isUsersCheckComing = false
    /// The rescan that is running for it now. Canceling only this one makes way.
    private var part: Task<(ScheduledRescan, (any Error)?), Never>? {
        didSet { updateStatus() }
    }
    /// Whether the user stopped the check that is still ending.
    private var isStopped = false
    /// The check of chosen folders, from its start until it has ended for good, and what it is
    /// about. Set together, but the folders first, so that they are known when it says
    /// that it has started.
    private var folderCheck: Task<End, Never>?
    private var chosenFolderIDs: [Int64]? {
        didSet { updateStatus() }
    }
    private var isFolderCheckStopped = false
    /// A check of chosen folders that lost the volume. It goes on once that is back, unless the user
    /// starts another check before.
    private var interruptedFolderCheck: ScheduledRescan?
    /// The folder that the check of chosen folders makes ready for a move, if it does that.
    private var readiedFolderID: Int64? {
        didSet { updateStatus() }
    }
    /// Those that come after it, in the order in which the user asked.
    private var waitingMoves: [(folderID: Int64, others: Set<Int64>)] = [] {
        didSet { updateStatus() }
    }
    /// The work that is going on, or that a check is making way for.
    private var ongoingWork: [Work] = []
    /// How often a check had to make way, or would have had to.
    private var makeWayRequests = 0

    /// Behind a lock, so that `status` can be read at once.
    private nonisolated let storedStatus = Mutex((status: Status.idle, folderIDs: [Int64]?.none, moves: [Int64]()))

    /// What the check is doing now.
    ///
    /// Events don't have it as a value. The last event of one check and the first of the
    /// next can arrive in any order, and an old value would then replace a newer one.
    public nonisolated var status: Status {
        storedStatus.withLock { $0.status }
    }

    /// The folders of the check that goes on, or nil if there is none or it is about the
    /// whole library. A value to ask for, not one in an event, for the same reason.
    public nonisolated var folderIDs: [Int64]? {
        storedStatus.withLock { $0.folderIDs }
    }

    /// The folders that are being made ready for a move or wait for that, in their order.
    public nonisolated var foldersReadiedForMove: [Int64] {
        storedStatus.withLock { $0.moves }
    }

    /// `hashingLimit` is how many files one check may hash. `pauseBeforeContinuing`
    /// waits for `pauseLength`, and throws if its task is canceled.
    public init(
        store: any CatalogStore,
        indexer: CatalogIndexer,
        clock: any CatalogClock,
        hashingLimit: Int = ScheduledRescan.defaultHashingLimit,
        pauseBeforeContinuing: @escaping @Sendable () async throws -> Void,
        report: @escaping @Sendable (Event) async -> Void
    ) {
        self.store = store
        self.indexer = indexer
        self.clock = clock
        self.hashingLimit = hashingLimit
        self.pauseBeforeContinuing = pauseBeforeContinuing
        self.report = report
    }

    private func updateStatus() {
        let hasCheck = check != nil || chosenFolderIDs != nil
        let status: Status = part != nil ? .running : hasCheck ? .waiting : .idle
        let moves = [readiedFolderID].compactMap(\.self) + waitingMoves.map(\.folderID)
        storedStatus.withLock { $0 = (status, chosenFolderIDs, moves) }
    }

    // MARK: - Running a check

    /// Check for Changes: a check of all folders that the user asked for. It begins with
    /// `firstFolder`, which is the one that they see.
    ///
    /// Ends a check that only reads photos. What that leaves is due again after this one.
    public func runForUser(beginningWith firstFolder: FirstFolder? = nil) async -> End? {
        // This one looks at those folders too.
        interruptedFolderCheck = nil
        if let check, isOnlyReading {
            isUsersCheckComing = true
            check.cancel()
            _ = await check.value
            isUsersCheckComing = false
        }
        return await run(
            ScheduledRescan(beginningWith: firstFolder, hashingLimit: hashingLimit), isAutomatic: false
        )
    }

    /// Check Folder for Changes: a check of these folders and everything inside them.
    ///
    /// Another check stops at the next file and goes on afterwards. An index job or an opened folder
    /// doesn't: then this one comes right after it. Returns nil without doing anything if there is
    /// such a check already.
    public func runForUser(inFolders folderIDs: [Int64]) async -> End? {
        await run(
            ScheduledRescan(ofFolders: folderIDs, hashingLimit: hashingLimit), inFolders: folderIDs, isAutomatic: false
        )
    }

    /// Read Them Now: a check of a folder that the user wants to move outside chidori, which also reads
    /// all that has to be known for that (`MoveReadiness`). Returns at once.
    ///
    /// If there is a check of chosen folders already, this one comes after it.
    ///
    /// - Parameter others: Folders elsewhere that it looks at too.
    public func readyMove(ofFolder folderID: Int64, with others: Set<Int64>) {
        guard !foldersReadiedForMove.contains(folderID) else { return }
        waitingMoves.append((folderID, others))
        startNextMove()
    }

    /// Does nothing during a check of chosen folders, which calls this at its end.
    private func startNextMove() {
        guard chosenFolderIDs == nil, !waitingMoves.isEmpty else { return }
        let next = waitingMoves.removeFirst()
        // It sets `chosenFolderIDs` before its first `await`, so no other check comes in between.
        Task.immediate {
            _ = await run(
                ScheduledRescan(readyingMoveOf: next.folderID, with: next.others),
                inFolders: [next.folderID], isAutomatic: false)
        }
    }

    /// Finds out at once which folders only got another name, because the user has just opened one of them
    /// (`RescanReport.waitsForNewName`). Returns at once.
    ///
    /// Next to another check or other work, it does nothing. That check begins with them when it goes on, and
    /// without one, the next look does (`runWhenDue`).
    public func compareRenamedFolders() {
        Task.immediate {
            _ = await run(ScheduledRescan(onlyComparingNamesWithLimit: hashingLimit), isAutomatic: true)
        }
    }

    private func run(_ rescan: ScheduledRescan, inFolders folderIDs: [Int64], isAutomatic: Bool) async -> End? {
        guard chosenFolderIDs == nil else {
            return nil
        }
        interruptedFolderCheck = nil
        isFolderCheckStopped = false
        chosenFolderIDs = folderIDs
        readiedFolderID = rescan.readiesMove ? folderIDs.first : nil
        let task = Task.immediate { await runToEnd(rescan, isAutomatic: isAutomatic) }
        folderCheck = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Runs one check to its end, however often it has to make way. Canceling the
    /// caller ends it too.
    ///
    /// Returns nil without doing anything if there is a check already, or other work.
    /// Only for a folder that the user opened, it starts and makes way at once: opening
    /// one and starting a check in the same moment can arrive here in any order.
    /// `isAutomatic` says whether it starts by itself. Then one of the user's goes first.
    func run(_ rescan: ScheduledRescan, isAutomatic: Bool) async -> End? {
        guard check == nil, chosenFolderIDs == nil, ongoingWork.allSatisfy({ $0 == .openedFolder }),
              !isAutomatic || !isUsersCheckComing else {
            return nil
        }
        isOnlyReading = !rescan.looksForChanges
        // A task of its own, so that `stop` can cancel it whoever started it.
        // `Task` would start it a moment later, when other work may have come in.
        // `Task.immediate` runs it up to its first real `await`, so `part` is set now.
        let task = Task.immediate { await runToEnd(rescan, isAutomatic: isAutomatic) }
        check = task
        if !ongoingWork.isEmpty {
            // It hasn't read anything yet, so the folder needn't wait for it.
            part?.cancel()
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Which check a Stop is about: the one that the window showed when it offered it.
    ///
    /// By the time that a click arrives, that check can be over and another one can go on. Without
    /// this, the click would end that one.
    public enum StoppedCheck: Sendable {
        /// Stop Checking for a check of all folders. The next one is due after a day, or once
        /// chidori is reopened.
        case allFolders
        /// Stop Checking for a check of chosen folders. It puts off nothing, and a check that made
        /// way for it goes on.
        case chosenFolders
        /// Stop Reading Photos. Reading goes on after the next check of all folders, which is due as
        /// if nothing was stopped.
        case onlyReading
    }

    /// Ends this check, also while it waits to go on, and returns then. Does nothing if there is no
    /// such check anymore, whatever else goes on. Only reading photos goes on by itself a moment after it
    /// reached the hashing limit, so stopping it in between holds as well.
    public func stop(_ stopped: StoppedCheck) async {
        switch stopped {
        case .chosenFolders:
            guard let folderCheck else { return }
            isFolderCheckStopped = true
            folderCheck.cancel()
            _ = await folderCheck.value
        case .allFolders, .onlyReading:
            guard let check else {
                if stopped == .onlyReading { isReadingGivenUp = true }
                return
            }
            guard isOnlyReading == (stopped == .onlyReading) else { return }
            isStopped = true
            check.cancel()
            _ = await check.value
        }
    }

    private func runToEnd(_ rescan: ScheduledRescan, isAutomatic: Bool) async -> End {
        var rescan = rescan
        let startTime = clock.nowMilliseconds()
        var end = End.stopped
        var firstEvent = Event.started(isAutomatic: isAutomatic, looksForChanges: rescan.looksForChanges)
        var canRun = true
        let isOfFolders = rescan.folderIDs != nil
        if isOfFolders {
            await report(.startedFolders(isAutomatic: isAutomatic))
            firstEvent = .statusChanged
            // The other check, which can't go on while there is this one.
            if let part {
                part.cancel()
                _ = await part.value
            }
            // Those were the numbers of the other one.
            indexer.forgetCheckProgress()
            canRun = Task.isCancelled ? false : ongoingWork.isEmpty ? true : await waitToContinue(&rescan)
        }
        parts: while canRun {
            do {
                try await runPart(of: &rescan, telling: firstEvent)
                recordEnd(of: rescan)
                end = .gotThrough
                break parts
            } catch is CancellationError {
                // It made way or was stopped, which `waitToContinue` tells apart.
                firstEvent = .statusChanged
                canRun = await waitToContinue(&rescan)
            } catch IndexingError.imageDecoderUnavailable {
                // Everything else is done, so what comes next doesn't depend on ffprobe.
                recordEnd(of: rescan)
                // Told before the end, because a selected photo may have been recognized.
                await report(.found(rescan.takeChanges()))
                end = .failed(IndexingError.imageDecoderUnavailable)
                break parts
            } catch {
                switch error {
                case IndexingError.volumeUnavailable, IndexingError.volumeDisconnected:
                    recordEnd(of: rescan, cutShortSince: rescan.goingOnSince ?? startTime)
                    end = .lostVolume(error)
                default:
                    giveUp(rescan)
                    end = .failed(error)
                }
                let onlyKnownHere = rescan.takeWhatOnlyTheCheckKnows()
                if !onlyKnownHere.isEmpty { await report(.found(onlyKnownHere)) }
                break parts
            }
        }
        await report(.ended(end))
        switch end {
        case .gotThrough, .stopped: await report(.found(rescan.takeChanges()))
        case .lostVolume, .failed: break
        }
        indexer.forgetCheckProgress()
        if isOfFolders {
            return await endFolderCheck(rescan, end)
        }
        // The user may have stopped it when it was nearly over.
        if isStopped {
            isStopped = false
            giveUp(rescan)
            end = .stopped
        }
        check = nil
        await report(.over(end))
        return end
    }

    /// Nothing is remembered about when all folders are due.
    private func endFolderCheck(_ rescan: ScheduledRescan, _ found: End) async -> End {
        // The user may have stopped it when it was nearly over.
        let end = isFolderCheckStopped ? .stopped : found
        folderCheck = nil
        chosenFolderIDs = nil
        readiedFolderID = nil
        let hasSeenAll: Bool
        switch end {
        case .gotThrough, .failed(IndexingError.imageDecoderUnavailable):
            hasSeenAll = true
        case .lostVolume:
            interruptedFolderCheck = rescan
            hasSeenAll = false
        case .stopped, .failed:
            hasSeenAll = false
        }
        if hasSeenAll, let folderReport = rescan.folderReport {
            await report(.checkedFolders(folderReport))
        }
        await report(.over(end))
        // After an outage, they wait until the volume is back.
        if case .lostVolume = end { return end }
        startNextMove()
        return end
    }

    /// Runs `rescan`, or what is left of it, in a task that `begin` can cancel. That
    /// first tells `event`, so work that starts meanwhile finds the check running.
    ///
    /// What matching finds at its start is told at once, and so are new names of folders and what the folders that
    /// seem changed show: until it is shown, a label for a moved photo is refused, and the rest can take hours.
    private func runPart(of rescan: inout ScheduledRescan, telling event: Event) async throws {
        // A task can't change a local variable of its creator, so it works on a
        // copy and returns it.
        let task = Task { [rescan] in
            var rescan = rescan
            var failure: (any Error)?
            await report(event)
            do {
                try await indexer.compareRenamedFolders(&rescan)
                tell(rescan.takeChanges())
                if !rescan.onlyComparesNames {
                    try await indexer.matchLeftovers(&rescan)
                    tell(rescan.takeChanges())
                    try await indexer.checkChangedFolders(&rescan)
                    tell(rescan.takeChanges())
                    try await indexer.rescanScheduledFolders(&rescan)
                }
            } catch {
                failure = error
            }
            // Here and not below, because `begin` may continue first.
            part = nil
            return (rescan, failure)
        }
        part = task
        let (result, failure) = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        rescan = result
        if let failure {
            throw failure
        }
    }

    /// Neither the check nor a folder the user opens waits until it is shown.
    private func tell(_ found: FoundChanges) {
        if !found.isEmpty { Task { await report(.found(found)) } }
    }

    /// Waits until a check that made way may go on, and meanwhile tells what it has
    /// found. Returns false if the check was stopped.
    ///
    /// It waits until no other work goes on. While the user opens one folder after the
    /// other, it also waits for a pause between them, so that not every click has to
    /// interrupt it again. After `maxPausesForClicks` it goes on anyway, so clicking
    /// can't hold it up forever.
    ///
    /// A check of chosen folders is such work for the other check.
    ///
    /// Nothing comes between its last look at other work and the caller, which starts
    /// the rescan without another `await`.
    private func waitToContinue(_ rescan: inout ScheduledRescan) async -> Bool {
        await report(.statusChanged)
        var pauses = 0
        var requests: Int
        repeat {
            requests = makeWayRequests
            do {
                try await pauseBeforeContinuing()
            } catch {
                return false
            }
            pauses += 1
            if !ongoingWork.contains(.openedFolder), !rescan.changes.isEmpty {
                await report(.found(rescan.takeChanges()))
            }
        } while !ongoingWork.isEmpty
            || (chosenFolderIDs != nil && rescan.folderIDs == nil)
            || (requests != makeWayRequests && pauses < Self.maxPausesForClicks)
        return !Task.isCancelled
    }

    // MARK: - Making way

    /// Does `work` while no check runs, and returns what it returned. A check that
    /// exists goes on later by itself. Hashes that were already made are kept, and no
    /// folder changes its state.
    ///
    /// `work` starts once a running check has made way. Everything may have changed
    /// meanwhile, so it must look again at what the caller checked before.
    ///
    /// Only an automatic index job is refused while a check is running that looks at folders, or
    /// one of the user's is about to, or there is one of chosen folders: then `work` doesn't start,
    /// and this returns nil.
    ///
    /// `isolation` is filled in by the compiler. It lets `work` run where the caller
    /// does, such as on the main actor, and not in this actor.
    @discardableResult
    public func during<Value>(
        _ kind: Work,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async -> Value
    ) async -> Value? {
        guard await begin(kind) else {
            return nil
        }
        let value = await work()
        await end(kind)
        return value
    }

    /// Returns false if the work must not start. Otherwise no check starts or goes on
    /// until `end` is called, already while a running one still makes way.
    private func begin(_ work: Work) async -> Bool {
        if work == .automaticIndexJob, isUsersCheckComing || chosenFolderIDs != nil || part != nil && !isOnlyReading {
            return false
        }
        ongoingWork.append(work)
        switch work {
        case .openedFolder, .usersIndexJob, .automaticIndexJob:
            makeWayRequests += 1
            if let part {
                part.cancel()
                _ = await part.value
            }
        case .choosingFolders:
            break
        }
        return true
    }

    private func end(_ work: Work) {
        if let index = ongoingWork.firstIndex(of: work) {
            ongoingWork.remove(at: index)
        }
    }

    // MARK: - Checks that start by themselves

    /// Leaves the NAS to the first photos after launch.
    private static let pauseAfterLaunch = Duration.seconds(30)
    /// How often to look whether a check is due. That is cheap, and a check that
    /// couldn't run is made soon after the NAS is back or indexing is done. It is
    /// also the pause before the photos that a check left are read, unless that check reached its
    /// hashing limit. Then the next one comes after `pauseLength`: reading makes way for everything that the
    /// user waits for anyway, and with a pause of minutes it would stand still for a quarter of the time.
    private static let pauseBetweenLooks = Duration.seconds(5 * 60)

    /// Runs each check that is due, until its caller is canceled, which also ends a
    /// running one. It looks again and again instead of working out how long to sleep. So
    /// it doesn't matter if the clock is changed, the NAS is away or something else makes
    /// a check due meanwhile.
    ///
    /// `current` returns the actor for the open catalog, or nil before there is one. So
    /// this can start with the app, and the first pause counts from there. `canStart` is
    /// asked only when a check is due. `pause` waits for that long, and throws if its task
    /// is canceled.
    public static func runWhenDue(
        _ current: @Sendable () async -> ChangeChecks?,
        if canStart: @Sendable () async -> Bool,
        pause: @Sendable (Duration) async throws -> Void
    ) async {
        var length = pauseAfterLaunch
        while (try? await pause(length)) != nil {
            let goesOn = await current()?.runDueCheck(if: canStart) ?? false
            length = goesOn ? pauseLength : pauseBetweenLooks
        }
    }

    /// Next to other work, it does nothing: the check stays due.
    ///
    /// Returns whether the last check that it ran got through, but reached its hashing limit, so that more
    /// photos are left to read. After an outage or a failure, trying again at once wouldn't help.
    private func runDueCheck(if canStart: @Sendable () async -> Bool) async -> Bool {
        if interruptedFolderCheck != nil, await canStart(), !Task.isCancelled, ongoingWork.isEmpty,
           let rescan = interruptedFolderCheck, let folderIDs = rescan.folderIDs {
            _ = await run(rescan, inFolders: folderIDs, isAutomatic: true)
        }
        // Left by a check that lost the volume and was dropped for one of all folders.
        if !waitingMoves.isEmpty, await canStart(), !Task.isCancelled { startNextMove() }
        var next = await dueCheck()
        var goesOn = false
        // While the window was asked, the loop may have been canceled, or other work started.
        while let rescan = next, await canStart(), !Task.isCancelled, ongoingWork.isEmpty,
              let end = await run(rescan, isAutomatic: true) {
            goesOn = if case .gotThrough = end { last?.hasReachedLimit == true } else { false }
            // Reading photos ends when a check of all folders is due, which then doesn't wait for another look.
            next = rescan.looksForChanges ? nil : try? dueCheckOfAllFolders()
        }
        return goesOn
    }

    // MARK: - Which check is due

    /// `start` is when a check began that lost the volume, or nil if it got through. One that
    /// only reads photos says nothing about when all folders are due, and one of chosen folders says
    /// nothing at all.
    private func recordEnd(of rescan: ScheduledRescan, cutShortSince start: Int64? = nil) {
        // One that only compares names says nothing about what is left to read.
        guard rescan.folderIDs == nil, !rescan.onlyComparesNames else { return }
        last = rescan
        isReadingCutShort = !rescan.looksForChanges && start != nil
        if rescan.looksForChanges {
            lastEnd = start.map { .cutShort(startedAt: $0) } ?? .finished
            if start == nil, rescan.isDaily { lastDailyAt = clock.nowMilliseconds() }
            isReadingGivenUp = false
        }
    }

    /// Nothing of its kind is due soon. Giving up reading photos doesn't put off a check of all folders.
    private func giveUp(_ rescan: ScheduledRescan) {
        guard rescan.folderIDs == nil else { return }
        if rescan.looksForChanges {
            lastEnd = .givenUp(at: clock.nowMilliseconds())
        } else {
            isReadingGivenUp = true
        }
    }

    /// Which check the time of the last one makes due. Throws if the catalog can't be read.
    private func scheduledCheck() throws -> RescanSchedule.Check {
        guard let volumeID = try store.rootFolder()?.volumeID else {
            return .none
        }
        // The one in memory may have left something out. That doesn't make it due any sooner.
        let lastDailyAt = try lastDailyAt ?? store.lastCompleteRescanAt(volumeID: volumeID)
        return RescanSchedule(
            lastRescanAt: try store.lastScheduledRescanAt(volumeID: volumeID), lastDailyAt: lastDailyAt, lastEnd: lastEnd
        ).dueCheck(at: clock.nowMilliseconds())
    }

    private func dueCheckOfAllFolders() throws -> ScheduledRescan? {
        guard case .allFolders(let start, let isDaily) = try scheduledCheck() else {
            return nil
        }
        // The next one tries everything again.
        let previous = if case .cutShort = lastEnd { last } else { nil as ScheduledRescan? }
        return ScheduledRescan(goingOnSince: start, with: previous, isDaily: isDaily, hashingLimit: hashingLimit)
    }

    /// The check that is due now, or nil if none is: one of all folders, or one that only
    /// reads the photos that have no fingerprint yet.
    func dueCheck() async -> ScheduledRescan? {
        do {
            guard case .fingerprints(let end) = try scheduledCheck() else {
                return try dueCheckOfAllFolders()
            }
            // Asking the catalog what is left takes about a second in a large library.
            guard !isReadingGivenUp else { return nil }
            if !isReadingCutShort, try await !indexer.hasLeftToFingerprint(after: last) {
                return nil
            }
            return ScheduledRescan(readingWhatIsLeftAfter: last, until: end, hashingLimit: hashingLimit)
        } catch {
            // A check couldn't read the catalog either. It is asked again soon.
            return nil
        }
    }
}
