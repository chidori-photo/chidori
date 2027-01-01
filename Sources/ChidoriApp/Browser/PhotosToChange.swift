import ChidoriDomain
import ChidoriServices

/// The details of selected photos that the window hasn't loaded, as they were when the
/// photos were selected.
///
/// A label, rating or keyword goes only to photos that are still as the user chose them (decision 0021,
/// section 2). For photos that nobody scrolled to, as after ⌘A, the window knows only
/// the IDs, and an ID can stand for another photo later. So the details are read as soon
/// as a photo is selected. Read right before the change, they would always fit.
struct UnseenSelection: Sendable {
    /// Reads details in the background. Once nobody can need them anymore, neither the
    /// selection nor a change that waits, it stops.
    fileprivate final class Read: Sendable {
        private let task: Task<Details, Never>

        init(_ task: Task<Details, Never>) { self.task = task }

        deinit { task.cancel() }

        var details: Details {
            get async { await task.value }
        }
    }

    /// Those that couldn't be read are missing.
    fileprivate struct Details: Sendable {
        var items: [Int64: MediaItem] = [:]
        /// Those of the missing ones for which the catalog gave no answer. The others weren't there.
        var unread: Set<Int64> = []
        /// Whether that was because the catalog is damaged.
        var foundDamage = false
    }

    /// Photos that were selected at the same time. Each photo is in one batch at most.
    fileprivate struct Batch: Sendable {
        var ids: Set<Int64>
        /// Holds the result too. So nothing has to be put together when it is done.
        let read: Read
    }

    fileprivate private(set) var batches: [Batch] = []
    private var ids: Set<Int64> = []

    /// Forgets what isn't selected anymore. If it is selected again, it counts as it is
    /// by then.
    fileprivate mutating func keep(_ selected: Set<Int64>) {
        guard !ids.isSubset(of: selected) else {
            return
        }
        ids.formIntersection(selected)
        for index in batches.indices {
            batches[index].ids.formIntersection(selected)
        }
        batches.removeAll(where: \.ids.isEmpty)
    }

    fileprivate func contains(_ id: Int64) -> Bool { ids.contains(id) }

    /// What was read of these photos before no longer counts.
    fileprivate mutating func add(_ newIDs: Set<Int64>, _ read: Read) {
        guard !newIDs.isEmpty else {
            return
        }
        keep(ids.subtracting(newIDs))
        ids.formUnion(newIDs)
        batches.append(Batch(ids: newIDs, read: read))
    }

    mutating func forget(_ oldIDs: Set<Int64>) {
        keep(ids.subtracting(oldIDs))
    }
}

/// The photos that a key, a press or an open menu is about: those that were selected when it began.
///
/// Whatever changes photos asks for them, and `AppModel.photosToChange` refuses if others are selected
/// by then, or if they didn't look selected when it began. `PhotoButton` has them for a press, and `AppModel.photosOfMenuItem` for a menu. So only what
/// begins and ends at once, such as a key, may take `AppModel.photosNow`.
struct PhotosMeant {
    let selection: MediaSelection
    /// Whether the user selected them. If not, it is one photo whose menu he opened, and it doesn't matter
    /// what is selected.
    var areSelected = true
    /// That photo as it was then. Nil while its details are loading.
    var clicked: MediaItem?
    /// Whether they looked selected when it began. The selection can be ahead of the window (`SeenSelection`).
    var lookedSelected = true

    var count: Int { selection.count }
}

/// The photos that a change of labels, ratings or keywords goes to, as the user saw or selected
/// them. Made the moment the user acts: whatever is selected afterwards isn't changed.
///
/// `AppModel.photosToChange` is the one place that decides what a photo was, in folders and smart
/// collections. The catalog then refuses the change if one is something else by now.
struct PhotosToChange: Sendable {
    let itemIDs: Set<Int64>
    /// Those that were in view when the user acted. The others can be selected without the user
    /// remembering it.
    let inView: Set<Int64>
    private let seen: [MediaItem]
    private let unseen: [UnseenSelection.Batch]
    /// Those whose picture may have shown another file (`SeenPhotos`). Nobody knows which of the two
    /// photos is meant.
    fileprivate let unclear: Set<Int64>
    /// What some of `unseen` were when the user looked at them before.
    private let seenBefore: [Int64: MediaItem]
    /// When he chose them.
    fileprivate let moment: SeenPhotos.Moment

    var count: Int { itemIDs.count }
    var hasUnseen: Bool { !unseen.isEmpty }

    fileprivate init(
        itemIDs: Set<Int64>, inView: Set<Int64>, seen: [MediaItem], unseen: [UnseenSelection.Batch],
        unclear: Set<Int64>, seenBefore: [Int64: MediaItem], moment: SeenPhotos.Moment
    ) {
        self.itemIDs = itemIDs
        self.inView = inView
        self.seen = seen
        self.unseen = unseen
        self.unclear = unclear
        self.seenBefore = seenBefore
        self.moment = moment
    }

    /// What is known of them when they are about to be changed.
    struct Details: Sendable {
        /// One that couldn't be found when it was selected is missing, and so is one that isn't, or may
        /// not be, the photo that the user saw.
        let items: [MediaItem]
        /// Those of the missing ones that the catalog couldn't read.
        let unread: Set<Int64>
        fileprivate let count: Int
        fileprivate let foundDamage: Bool

        /// All of them. If one is missing, none of them may be changed, so this throws then.
        func all() throws(CatalogError) -> [MediaItem] {
            guard items.count == count else {
                throw foundDamage ? .damaged : .mediaItemNotFound(0)
            }
            return items
        }
    }

    /// Their details, once those of the last ones are read.
    @concurrent func details() async -> Details {
        var items = seen
        var unread: Set<Int64> = []
        var foundDamage = false
        for batch in unseen {
            let details = await batch.read.details
            foundDamage = foundDamage || details.foundDamage
            unread.formUnion(details.unread.intersection(batch.ids))
            for case let item? in batch.ids.lazy.map({ details.items[$0] })
            where seenBefore[item.id].map(item.isAnotherPhoto) != true {
                items.append(item)
            }
        }
        if !unclear.isEmpty {
            items.removeAll { unclear.contains($0.id) }
        }
        return Details(items: items, unread: unread, count: count, foundDamage: foundDamage)
    }

    /// How many of them can't get keywords, as far as the window knows.
    @concurrent func countOfThoseWithoutKeywords() async -> Int {
        await details().items.count { !$0.canGetKeywords }
    }
}

extension AppModel {
    /// Reads the details of selected photos that aren't loaded and that it doesn't know
    /// yet, in the background. `selection` calls this whenever it changes.
    ///
    /// Selecting photos that are in view reads nothing. Of a selection that grows, only
    /// the new ones are read, and of more than `labelLimit` none, because those can't
    /// be changed anyway.
    func readUnseenSelectedItems() {
        guard let environment, let contents = folderContents else {
            seenPhotos.unseen = UnseenSelection()
            return
        }
        // Of too many as well: what a photo was still counts once fewer are selected.
        seenPhotos.unseen.keep(selection.itemIDs)
        guard selection.count <= labelLimit else {
            return
        }
        let missing = selection.itemIDs.filter {
            contents.loadedItems[$0] == nil && !seenPhotos.unseen.contains($0)
        }
        guard !missing.isEmpty else {
            return
        }
        seenPhotos.unseen.add(missing, readDetails(of: missing, in: contents, using: environment))
    }

    /// Keeps what the window knows of selected photos whose details are about to go, because the
    /// folder doesn't have them for the moment. They stay selected until the next refresh. By then
    /// an item can be back and stand for another photo.
    func rememberChosenPhotos(among itemIDs: Set<Int64>) {
        var details: [Int64: MediaItem] = [:]
        for id in itemIDs where selection.contains(id) && !seenPhotos.unseen.contains(id) {
            details[id] = folderContents?.loadedItems[id]
        }
        guard !details.isEmpty else {
            return
        }
        seenPhotos.unseen.add(Set(details.keys), UnseenSelection.Read(Task { [details] in .init(items: details) }))
    }

    /// The items that take the place of those that are gone, but none that the window knows to be
    /// another photo than the user chose. Another file can be saved in any place, before the check
    /// as well as after it. Nor any for a photo whose picture was that of such a file already.
    func withoutOtherPhotos(_ replacements: [Int64: MediaItem]) -> [Int64: MediaItem] {
        guard !replacements.isEmpty, let loadedItems = folderContents?.loadedItems else {
            return [:]
        }
        return replacements.filter { itemID, other in
            // What it hasn't loaded, `selectInstead` finds out about.
            let now = loadedItems.needsReading(other.id) ? nil : loadedItems[other.id]
            // Its details may have been released since the user saw it.
            let chosen = loadedItems[itemID] ?? seenPhotos.whatWasActive(itemID)
            return !seenPhotos.sawOtherFile(itemID)
                && chosen.map(other.isAnotherPhoto) != true
                && now?.isAnotherPhoto(than: other) != true
        }
    }

    /// Changes the selection so that these items take the place of some that are gone.
    ///
    /// What the user chose is still the photo from before. So a change reaches the new item only if
    /// that stood for this photo when the check found it, and still does.
    func selectInstead<Result>(_ others: [Int64: MediaItem], _ change: () -> Result) -> Result {
        // If the user has selected the other one instead, it counts as it was then.
        let replaced = others.filter { selection.contains($0.key) }
        let batches = seenPhotos.unseen.batches.filter { !$0.ids.isDisjoint(with: replaced.keys) }
        let result = change()
        let new = replaced.filter { selection.contains($0.value.id) }
        guard !new.isEmpty else {
            return result
        }
        for other in new.values
        where folderContents?.loadedItems[other.id]?.isAnotherPhoto(than: other) == true {
            // From before the check, and not what the user chose.
            folderContents?.loadedItems.remove(other.id)
            thumbnails.remove(other.id)
        }
        seenPhotos.unseen.add(Set(new.values.map(\.id)), UnseenSelection.Read(Task {
            // Two checks can find the same item in the places of two photos.
            var details = Dictionary(new.values.map { ($0.id, $0) }) { first, _ in first }
            for batch in batches {
                let chosen = await batch.read.details.items
                for (itemID, other) in new
                where batch.ids.contains(itemID) && chosen[itemID].map(other.isAnotherPhoto) != false {
                    details[other.id] = nil
                }
            }
            return .init(items: details)
        }))
        return result
    }

    private func readDetails(
        of itemIDs: Set<Int64>, in contents: OpenFolderContents, using environment: AppEnvironment
    ) -> UnseenSelection.Read {
        let store = environment.catalogStore
        return UnseenSelection.Read(Task.detached(priority: .userInitiated) {
            let ids = Array(itemIDs)
            var details = UnseenSelection.Details()
            details.items.reserveCapacity(ids.count)
            // In parts, because a read that has started can't be interrupted.
            for start in stride(from: 0, to: ids.count, by: 2_000) where !Task.isCancelled {
                let part = ids[start..<min(start + 2_000, ids.count)]
                do {
                    let items = try store.mediaItems(ids: Array(part))
                    // One that has just left the view isn't one that the user could mean.
                    for item in items where contents.includes(item) {
                        details.items[item.id] = item
                    }
                } catch {
                    details.unread.formUnion(part)
                    if case CatalogError.damaged = error {
                        details.foundDamage = true
                    }
                }
            }
            return details
        })
    }

    /// What a change is about that begins now.
    var photosNow: PhotosMeant { PhotosMeant(selection: selection, lookedSelected: looksSelected) }

    /// Whether the user can mean them: he saw them selected, and no others are by now.
    func areStillMeant(_ photos: PhotosMeant) -> Bool {
        // Takes no time as long as nobody changed the selection.
        !photos.areSelected || photos.lookedSelected && photos.selection.itemIDs == selection.itemIDs
    }

    /// These photos as the user saw them, and the others as they were on selecting them. Nil if others
    /// are selected by now, or if the window didn't show yet that these are.
    ///
    /// Of one that isn't selected and whose menu opened while it was loading, neither is known. The window
    /// never showed what it was, so it is read now.
    ///
    /// A selected one may have been shown before and released since, while too many were selected.
    /// `SeenPhotos` remembers what it was, and if it became another photo meanwhile, it can't be changed. One
    /// that was only moved can.
    func photosToChange(_ photos: PhotosMeant) -> PhotosToChange? {
        guard areStillMeant(photos) else {
            return nil
        }
        let itemIDs = photos.selection.itemIDs
        // What was read when a photo was selected counts, even if it is loaded by now: its item can
        // stand for another photo since, and nobody saw the first one.
        let seen = photos.clicked.map { [$0] }
            ?? itemIDs.compactMap { seenPhotos.unseen.contains($0) ? nil : folderContents?.loadedItems[$0] }
        let others = itemIDs.subtracting(seen.map(\.id))
        var unseen = seenPhotos.unseen.batches.compactMap { batch in
            let ids = batch.ids.intersection(others)
            return ids.isEmpty ? nil : UnseenSelection.Batch(ids: ids, read: batch.read)
        }
        // So many can't be changed anyway.
        if itemIDs.count <= labelLimit, let environment, let contents = folderContents {
            let unknown = others.filter { !seenPhotos.unseen.contains($0) }
            if !unknown.isEmpty {
                unseen.append(.init(ids: unknown, read: readDetails(of: unknown, in: contents, using: environment)))
            }
        }
        return PhotosToChange(
            itemIDs: itemIDs, inView: visibleItemIDs.intersection(itemIDs), seen: seen, unseen: unseen,
            unclear: seenPhotos.others(among: itemIDs), seenBefore: seenPhotos.whatWasActive(among: others),
            moment: moment)
    }

    /// Reads the photos again after a change to them was refused, and shows them. Those
    /// that stand for another photo now are deselected, and also those of which nobody
    /// knows what they were. From then on, the others count as they are.
    ///
    /// Meanwhile another photo can be in view under an ID that is still selected, so nothing may
    /// change photos (`canChangePhotos`). The lock is here and not where the change was refused,
    /// because that doesn't wait for this while chidori wants to quit (`unlessQuitting`). Then
    /// several can run at once, so they are counted.
    ///
    /// If a picture showed another file, reading the catalog doesn't help, so the folder is checked too,
    /// without waiting for that. The photo stays selected meanwhile, so that Loupe view goes on showing it.
    /// It can't be changed until the check has decided (`decideAboutOtherFiles`).
    ///
    /// - Parameters:
    ///   - known: What they were when the user chose them, as far as it is known.
    ///   - unread: Those of the others that the catalog couldn't read then.
    /// - Returns: What became of them, or nil if that can't be said (`RefusedPhotos`).
    @discardableResult
    func readRefusedItems(
        _ refused: PhotosToChange, known: [MediaItem], unread: Set<Int64> = [], using environment: AppEnvironment
    ) async -> RefusedPhotos? {
        refusedChanges.readCount += 1
        defer { refusedChanges.readCount -= 1 }
        for folderID in seenPhotos.folderIDs(ofOthersAmong: refused.itemIDs) {
            checkFolderOfPhoto(folderID)
        }
        let before = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        // Until they are compared, `seenPhotos` keeps the details from before. So a
        // change that the user makes meanwhile is refused as well.
        await loadLibrary(using: environment, refreshing: .everything)
        await readSelectedItems(using: environment)
        // Until then, the next change stays off.
        await waitForAnswer(to: filtering.request)
        guard let contents = folderContents else {
            return nil
        }
        // What is compared here is what counts afterwards.
        let shown = refused.itemIDs.compactMap { contents.loadedItems[$0] }
        let unseen = refused.itemIDs.intersection(selection.itemIDs).subtracting(shown.map(\.id))
        let read = readDetails(of: unseen, in: contents, using: environment)
        let details = await read.details.items
        let gone = await Task.detached(priority: .userInitiated) {
            var gone = refused.itemIDs.subtracting(before.keys).subtracting(refused.unclear)
            for item in shown + Array(details.values) {
                if let old = before[item.id], item.isAnotherPhoto(than: old) {
                    gone.insert(item.id)
                }
            }
            return gone
        }.value
        // One that couldn't be read stays as it was, so the next change is refused too. So does
        // one that has left the folder during the comparison.
        seenPhotos.unseen.forget(contents.loadedItems.loadedIDs(among: Set(shown.map(\.id))))
        seenPhotos.unseen.add(Set(details.keys).intersection(selection.itemIDs), read)
        deselectItems(gone)
        return RefusedPhotos(
            chosen: refused.itemIDs, at: refused.moment, unread: unread, selected: selection.itemIDs, now: moment,
            hasUnclear: !seenPhotos.others(among: selection.itemIDs).isEmpty)
    }
}
