import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// What the user can choose about the order of the photos: how they are sorted or
/// shuffled, and whether those in subfolders are shown.
///
/// Every choice goes through `change(to:)`. `AppModel+Ordering.swift` shows it.
extension AppModel {
    enum SortActionError: Error, Equatable, Sendable {
        case folderNotFound
        /// The open folder couldn't be shown in this way.
        case notChanged(OrderProgress)
        /// The same, but an order that the user chose before that appears after all.
        case earlierChoiceShown(OrderProgress)
        /// A folder couldn't be opened, because its order couldn't be worked out.
        case notOpened(OrderProgress)
        /// The same for the first folder after launch, which is shown without its
        /// subfolders then, and by filename instead of shuffled.
        case shownAlone(OrderProgress)
        /// `notOpened` for a sorted folder without its subfolders.
        case plainFolderNotOpened
        /// `shownAlone` for one. It is in the sort order from before, or by filename.
        case plainFolderInAnotherOrder

        var userMessage: String {
            // Without a value in parentheses, a case stands for all that are left: sorting.
            switch self {
            case .folderNotFound:
                return "This folder is no longer in the catalog. Choose another folder."
            case .notChanged(.shuffling):
                return "Couldn't shuffle the photos, so the order didn't change. Try again, or choose other shuffle settings."
            case .notChanged:
                return "Couldn't sort the photos, so nothing changed. Try again."
            case .earlierChoiceShown(.shuffling):
                return "Couldn't shuffle the photos, so you see the order that you chose before. Try again, or choose other shuffle settings."
            case .earlierChoiceShown:
                return "Couldn't sort the photos, so you see the order that you chose before. Try again."
            case .notOpened(.shuffling):
                return "Couldn't shuffle that folder, so it wasn't opened. Try again, or choose another sort order first."
            case .notOpened:
                return "Couldn't sort the photos of that folder and its subfolders, so it wasn't opened. Try again, or turn off Show Photos in Subfolders first."
            case .shownAlone(.shuffling):
                return "Couldn't shuffle this folder, so you see only its own photos, by filename. Try again, or choose other shuffle settings."
            case .shownAlone:
                return "Couldn't sort the photos of this folder and its subfolders, so you see only its own. Try again."
            case .plainFolderNotOpened:
                return "Couldn't sort the photos of that folder, so it wasn't opened. Try again."
            case .plainFolderInAnotherOrder:
                return "Couldn't sort the photos of this folder, so they aren't in the order that you chose. Try again."
            }
        }
    }

    /// What Try Again beside `sortError` shows, or nil if it can't help.
    var orderToTryAgain: TryAgain.Order? {
        sortError == nil || sortError == .folderNotFound ? nil : tryAgain.order
    }

    // MARK: - What the user does

    /// Shows the order that failed, with the settings and the seed from then. Opening something else or
    /// choosing another order takes the message away, so this is never about a folder that the user has left.
    func tryOrderAgain() async {
        guard let order = orderToTryAgain else {
            return
        }
        if openSource == order.source {
            await change(
                to: order.choice, seed: order.seed, turnsOnSubfolders: order.turnsOnSubfolders, isAgain: true)
        } else if let folderID = order.source.folderID {
            // It couldn't be opened, and the one from before is still there.
            await selectFolder(folderID, again: order)
        }
    }

    /// Sorts the photos of every folder in this way, or shuffles them with the settings
    /// used last.
    ///
    /// The selection stays on the same items while they are still shown.
    func setFolderSortOrder(_ order: FolderSortOrder) async {
        guard !isUpdatingSort else {
            return
        }
        guard order != requestedChoice.sortOrder else {
            // It may not be the saved one, if the first order after launch was
            // canceled. A pending order is saved once it is shown.
            if pendingOrder == nil {
                sortPreferenceStore.save(order)
            }
            sortError = nil
            return
        }
        var choice = choiceWithoutPendingShuffle
        choice.sortOrder = order
        await change(to: choice)
        if pendingOrder == nil, folderSortOrder == order {
            // Also if it was still shown, but not saved, as above.
            sortPreferenceStore.save(order)
        }
    }

    /// Whether the switch for subfolders does anything. The rules of a smart collection say
    /// themselves whether subfolders count.
    var canShowSubfolders: Bool { openSource?.collectionID == nil }

    /// Shows the photos of the folders below each folder, or no longer.
    func setShowsSubfolders(_ shows: Bool) async {
        guard canShowSubfolders else {
            return
        }
        var choice = requestedChoice
        choice.showsSubfolders = shows
        await change(to: choice)
        if pendingOrder == nil, showsSubfolders == shows {
            sortPreferenceStore.save(showsSubfolders: shows)
        }
    }

    /// Shuffles the open folder with these settings and keeps them for all folders, and
    /// so a new seed.
    ///
    /// If they balance folders, they need the photos of subfolders, so this also turns
    /// `showsSubfolders` on. It never turns it off, and in a smart collection it leaves it as
    /// it is.
    func applyShuffleSettings(_ change: ShuffleSettingsChange) async {
        // The settings always say which seed they show. If that one counts already, a
        // reshuffle that is running goes on.
        let requestedSeed = await environment?.shuffle.sessions.requestedSeed
        let seed = change.seed == requestedSeed.map(SeedChoice.given) ? .kept : change.seed
        // After the `await`, because the user may do something else during it.
        var choice = choiceWithoutPendingShuffle
        choice.sortOrder = .random
        choice.shuffleSettings = change.settings
        let turnsOnSubfolders = turnsOnSubfolders(change.settings)
        if turnsOnSubfolders {
            choice.showsSubfolders = true
        }
        await self.change(to: choice, seed: seed, turnsOnSubfolders: turnsOnSubfolders)
    }

    /// The strategy in use, or nil if the photos are sorted.
    var shuffleStrategyInUse: ShuffleStrategy? {
        folderSortOrder == .random ? ShuffleStrategy(shuffleSettings.configuration) : nil
    }

    /// The strategy and the options that the user chose last, even if their order isn't there
    /// yet. The menu and the shuffle settings both start from them, so that one choice right after
    /// another keeps the one before.
    var requestedShuffle: (strategy: ShuffleStrategy, options: ShuffleOptions) {
        let settings = requestedChoice.shuffleSettings
        var options = shuffleOptions
        options.remember(settings)
        return (ShuffleStrategy(settings.configuration), options)
    }

    /// Shuffles the open folder with this strategy and the options chosen last.
    func chooseShuffleStrategy(_ strategy: ShuffleStrategy) async {
        await applyShuffleSettings(
            ShuffleSettingsChange(settings: requestedShuffle.options.settings(for: strategy), seed: .kept))
    }

    /// Shuffles the open folder with the strategy chosen last, balanced by this.
    func balanceShuffle(by grouping: ShuffleGrouping) async {
        var (strategy, options) = requestedShuffle
        options.grouping = grouping
        await applyShuffleSettings(ShuffleSettingsChange(settings: options.settings(for: strategy), seed: .kept))
    }

    /// Whether choosing a shuffle that balances folders would turn on Show Photos in
    /// Subfolders. A shuffle that isn't there yet doesn't count, because another choice
    /// gives it up.
    var balancingFoldersTurnsOnSubfolders: Bool {
        !choiceWithoutPendingShuffle.showsSubfolders && canShowSubfolders
    }

    /// Whether choosing these settings would do that.
    func turnsOnSubfolders(_ settings: ShuffleSettings) -> Bool {
        settings.needsSubfolders && balancingFoldersTurnsOnSubfolders
    }

    /// Gives the app a new seed and shows the open folder in random order. The others
    /// follow when they are opened.
    func reshuffleCurrentFolder() async {
        guard openSource != nil else {
            return
        }
        var choice = requestedChoice
        choice.sortOrder = .random
        await change(to: choice, seed: .new, turnsOnSubfolders: pendingOrder?.turnsOnSubfolders == true)
    }

    /// A random seed for the shuffle settings. It counts once it is applied.
    func makeShuffleSeed() -> ShuffleSeed {
        environment?.shuffle.makeSeed() ?? .random()
    }

    /// What the shuffle settings start with: the settings and the seed chosen last, even if
    /// their order isn't there yet. Nil if no folder is open.
    func makeShuffleSettingsDraft() async -> ShuffleSettingsDraft? {
        guard let environment, openSource != nil else {
            return nil
        }
        let seed = await environment.shuffle.sessions.requestedSeed
        let (strategy, options) = requestedShuffle
        return ShuffleSettingsDraft(
            strategy: strategy, options: options, seed: seed,
            // A smart collection has the photos of all folders anyway.
            showsSubfolders: !balancingFoldersTurnsOnSubfolders, isForCollection: !canShowSubfolders)
    }

    // MARK: - Showing it

    /// What another choice starts from. A shuffle that isn't there yet is given up for
    /// it, with its settings. If the shuffle turned the switch for subfolders on, that is
    /// given up too, but not if the user did.
    private var choiceWithoutPendingShuffle: OrderChoice {
        guard let pendingOrder else {
            return orderChoice
        }
        var choice = pendingOrder.choice
        choice.shuffleSettings = shuffleSettings
        if pendingOrder.turnsOnSubfolders {
            choice.showsSubfolders = showsSubfolders
        }
        return choice
    }

    /// Shows the open folder in this way and makes it the choice for all folders, once
    /// its photos are there. The newest call counts.
    ///
    /// - Parameter isAgain: Whether it failed before. Then it isn't left out if it is the choice already,
    ///   as when the order of the open folder couldn't be worked out anew.
    private func change(
        to choice: OrderChoice, seed: SeedChoice = .kept, turnsOnSubfolders: Bool = false, isAgain: Bool = false
    ) async {
        guard !isUpdatingSort else {
            return
        }
        guard let environment, let source = openSource else {
            // There is no order that has to be complete first.
            if case let .given(seed) = seed {
                await environment?.shuffle.sessions.use(seed)
            }
            use(choice)
            sortError = nil
            return
        }
        guard isAgain || choice != requestedChoice || seed != .kept else {
            pendingOrder?.turnsOnSubfolders = turnsOnSubfolders
            sortError = nil
            return
        }
        collections.error = nil
        // Another shuffle takes over the seed of a reshuffle.
        let isReshuffled = seed != .kept || choice.sortOrder == .random && pendingOrder?.hasNewSeed == true
        if isStillShown(choice, in: source, seed: seed), await giveUpPendingOrder(using: environment) {
            return
        }
        let before = orderChoice
        let isOpening = folderContents?.source != source
        let isShown = await showOrder(
            of: source, choice, seed: seed, turnsOnSubfolders: turnsOnSubfolders)
        await finishLaunch(using: environment)
        guard isShown else {
            return
        }
        if choice != before || isReshuffled {
            say(FolderSortText.changed(from: before, to: choice, isReshuffled: isReshuffled))
        }
        if isOpening {
            // `selectFolder` or `openCollection` left this to the newest request.
            await finishOpening(using: environment)
        }
    }

    /// Whether the window still shows what the user goes back to, so that the pending
    /// order only has to be given up.
    private func isStillShown(_ choice: OrderChoice, in source: PhotoSource, seed: SeedChoice) -> Bool {
        guard let pendingOrder, choice == orderChoice,
              folderContents?.source == source, isShownOrderCurrent else {
            return false
        }
        return switch seed {
        // The user asked for a new order before, and another shuffle takes that over.
        case .kept: !(pendingOrder.hasNewSeed && choice.sortOrder == .random)
        case .new: false
        // The shuffle settings were opened before the reshuffle began.
        case let .given(seed): seed == shownOrder?.session.seed
        }
    }

    /// - Returns: False if the order was complete just before, so that the sessions no
    ///   longer have the one that is shown. It has to be worked out again.
    private func giveUpPendingOrder(using environment: AppEnvironment) async -> Bool {
        if let progress = endPendingOrder() {
            say(progress.ended)
        }
        sortError = nil
        await cancelRequest(using: environment)
        // During the `await`, the user may have chosen something else.
        guard pendingOrder == nil, !isShownOrderCurrent else {
            // A refresh may have ended while the order was pending.
            showNewestOrder()
            return true
        }
        return false
    }

    /// Cancels the request of a pending order that was ended here. The order can be
    /// complete already without the app knowing it, so this notes which one counts now, or
    /// ends the session if nothing shows one.
    func cancelRequest(using environment: AppEnvironment) async {
        if shownOrder == nil {
            await closeOrder()
        } else if let current = await environment.shuffle.sessions.cancel() {
            noteOrder(current, readAfter: .unknown)
        }
    }
}
