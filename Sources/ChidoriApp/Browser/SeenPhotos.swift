import Foundation
import ChidoriDomain
import ChidoriServices

/// What the user saw of photos, where the details that the window has loaded don't tell it.
///
/// A label, rating or keyword is for the photo that he saw (system invariant S9). The catalog compares
/// each photo with the details from the window, but those aren't always what he saw. This knows where they
/// differ. `AppModel.photosToChange` asks it before each change, and `AppModel.showReadItems` before it
/// takes over other details.
struct SeenPhotos {
    /// What looks selected in the window.
    var selection = SeenSelection()
    /// How often he has gone on: selected other photos, or opened or sorted something (`AppModel.moment`).
    var goneOnCount = 0
    /// The photos that he selected without seeing them.
    var unseen = UnseenSelection()
    /// The items whose picture showed another file than the one of their details, or perhaps did
    /// (`PictureSource`), as the window had them then. They stay after the picture is gone from memory, also
    /// while another folder is open, because the user can remember it.
    ///
    /// They are few. Each goes once its own folder was checked, whatever that found
    /// (`AppModel.decideAboutOtherFiles`). A check of all folders only takes away those whose details it
    /// changed, once the window reads them (`AppModel.showReadItems`).
    private var others: [Int64: OtherFile] = [:]
    /// Those of `others` whose picture came while their folder was being checked. The check may have passed
    /// their files before, so it doesn't decide about them.
    private var seenDuringCheck: Set<Int64> = []
    /// The active photo, and those that were active before and are still selected. He looked at each of them
    /// in Loupe view, or clicked it. With very many selected, the window releases their details.
    private var activeID: Int64?
    private var wereActive: [Int64: MediaItem] = [:]
    /// The large photo that Loupe view loaded last. It stays while the next one loads.
    var large: LargePicture?
    /// Those of `others` that `AppModel.decideAboutOtherFiles` is about to decide about.
    var beingDecided: Set<Int64> = []

    /// What the user has in front of him. It stays the same while chidori changes what is selected or there,
    /// and while he only looks at another one of the selected photos.
    struct Moment: Equatable, Sendable {
        /// `goneOnCount`.
        let goneOn: Int
        /// How often he chose another filter (`FilterState`).
        let filters: Int
    }

    private struct OtherFile {
        let item: MediaItem
        let source: PictureSource
    }

    /// A large photo in Loupe view.
    struct LargePicture {
        /// The item that it is shown for.
        var item: MediaItem
        let source: PictureSource
        /// The view that has it.
        let viewID: UUID
    }

    // MARK: - Pictures of other files

    /// - Parameter isDuringCheck: Whether the folder of the photo is being checked.
    mutating func noteOtherFile(
        inPlaceOf item: MediaItem, source: PictureSource = .unclear, isDuringCheck: Bool = false
    ) {
        // The check knows of one that was seen before it, also if the large photo shows it once more.
        if isDuringCheck, others[item.id]?.source != source {
            seenDuringCheck.insert(item.id)
        }
        others[item.id] = OtherFile(item: item, source: source)
    }

    /// Call it when a check of this folder begins. Returns the items that it is about to decide about.
    mutating func beginCheck(ofFolder folderID: Int64) -> [MediaItem] {
        seenDuringCheck.removeAll()
        return others.values.lazy.map(\.item).filter { $0.folderID == folderID }
    }

    /// Call it when the check is over. What was seen during it waits for the next one.
    mutating func endCheck() { seenDuringCheck.removeAll() }

    /// Whether the user saw yet another file during the check than the one that it found.
    func sawNewerFile(than item: MediaItem) -> Bool {
        guard seenDuringCheck.contains(item.id), let other = others[item.id],
              // A missing photo isn't what he saw in its place.
              !item.isMissing, item.isInSamePlace(as: other.item) else {
            return false
        }
        return other.source.otherFile?.isFile(of: item, inPlaceOf: other.item) != true
    }

    /// Keeps that for the item as it is now.
    mutating func keepNewerFile(for item: MediaItem) {
        if let source = others[item.id]?.source {
            others[item.id] = OtherFile(item: item, source: source)
        }
    }

    func sawOtherFile(_ itemID: Int64) -> Bool { others[itemID] != nil }

    /// The item as the window had it when its picture showed another file, or nil if none did.
    func itemWithOtherFile(_ itemID: Int64) -> MediaItem? { others[itemID]?.item }

    func others(among itemIDs: Set<Int64>) -> Set<Int64> { others.keys(among: itemIDs) }

    func folderIDs(ofOthersAmong itemIDs: Set<Int64>) -> Set<Int64> {
        Set(others(among: itemIDs).compactMap { others[$0]?.item.folderID })
    }

    mutating func forgetOther(_ itemID: Int64) {
        others[itemID] = nil
        seenDuringCheck.remove(itemID)
    }

    /// Whether the large photo that was loaded last is the one to show for this item.
    ///
    /// One that shows another file stays until its folder was checked. It also stays afterwards if the check
    /// found this very file.
    func showsLargePhoto(of item: MediaItem) -> Bool {
        guard let large else {
            return false
        }
        let isUndecided = large.item.id == item.id && sawOtherFile(item.id)
        return switch large.source {
        case .knownFile: large.item.id == item.id && large.item.isSameFile(as: item)
        case .anotherFile(let file): isUndecided || file?.isFile(of: item, inPlaceOf: large.item) == true
        case .unclear: isUndecided && large.item.isSameFile(as: item)
        }
    }

    // MARK: - Photos that were active

    /// Call it whenever the selection has changed.
    ///
    /// - Parameter details: What the window has loaded.
    mutating func follow(_ selection: MediaSelection, details: (Int64) -> MediaItem?) {
        // Also while so few are selected that the window keeps all details: more can follow.
        if let activeID, activeID != selection.activeID, selection.contains(activeID), let item = details(activeID) {
            wereActive[activeID] = item
        }
        activeID = selection.activeID
        // They are few: one for each photo that he went to.
        if !wereActive.isEmpty {
            wereActive = wereActive.filter { selection.contains($0.key) }
        }
    }

    /// What those among these photos were that he looked at before.
    func whatWasActive(among itemIDs: Set<Int64>) -> [Int64: MediaItem] {
        wereActive.isEmpty ? [:] : wereActive.filter { itemIDs.contains($0.key) }
    }

    /// What this photo was when he looked at it before.
    func whatWasActive(_ itemID: Int64) -> MediaItem? { wereActive[itemID] }

    /// Call it for the newer details of the same photo. A check can have read its content meanwhile, and only
    /// that tells later that it is still the same one after its file got another time.
    mutating func noteNewerDetails(_ item: MediaItem) {
        if wereActive[item.id] != nil {
            wereActive[item.id] = item
        }
    }

    /// From now on, the photo counts as the window has it.
    mutating func countAsItIs(_ itemID: Int64) {
        forgetOther(itemID)
        wereActive[itemID] = nil
        unseen.forget([itemID])
    }
}

extension AppModel {
    /// Call it for every picture of a photo that the window gets, before it is shown.
    ///
    /// The picture never changes the catalog. If it shows another file, or none is there anymore, the folder
    /// is checked soon, and that decides. If the NAS didn't say which file it is, a check would probably fail
    /// too, so nothing is checked until the user wants to change the photo (`readRefusedItems`).
    ///
    /// - Parameter item: As it was when the picture was asked for.
    func notePicture(_ source: PictureSource, of item: MediaItem) {
        guard source != .knownFile else {
            return
        }
        seenPhotos.noteOtherFile(
            inPlaceOf: item, source: source, isDuringCheck: shownCheck.rescannedFolderID == item.folderID)
        if source != .unclear {
            checkFolderOfPhoto(item.folderID)
        }
    }

    /// The same for the large photo in Loupe view.
    func noteLargePicture(_ picture: SeenPhotos.LargePicture) {
        seenPhotos.large = picture
        notePicture(picture.source, of: picture.item)
    }

    /// Which other file the user sees in the place of this photo right now, if a change would go to it.
    ///
    /// Only what is on the screen counts. In Loupe view, that is the large photo for the active one, however
    /// small the thumbnail in the filmstrip and whatever that shows. The large photo of the one before can
    /// still be in memory while the next one loads, but it isn't on the screen anymore. Nil if the picture is
    /// that of the earlier file, or if nobody knows which file it is of.
    private func otherFileInView(of itemID: Int64) -> PictureSource.SeenFile? {
        guard selection.contains(itemID) else {
            return nil
        }
        if loupe != nil, itemID == selectedItemID, let large = seenPhotos.large, large.item.id == itemID {
            return large.source.otherFile
        }
        guard visibleItemIDs.contains(itemID), case .loaded(let thumbnail)? = thumbnails[itemID] else {
            return nil
        }
        return thumbnail.photo.source.otherFile
    }

    /// What becomes of an item whose picture showed another file, now that its details have changed.
    enum OtherFileDecision {
        /// It stands for the very file that the user sees in this place. So it stays selected, and counts as
        /// it is now.
        case isWhatISee
        /// It doesn't stand for what is in this place anymore, for example because the photo has a label and
        /// is missing now. Another item may stand for the file that the user sees.
        case isElsewhere
        /// The user sees something else, or nothing.
        case isAnother
    }

    /// - Parameter then: The item when its picture showed another file.
    func decide(about item: MediaItem, seenAs then: MediaItem) -> OtherFileDecision {
        guard let file = otherFileInView(of: then.id) else {
            return .isAnother
        }
        if file.isFile(of: item, inPlaceOf: then) {
            return .isWhatISee
        }
        return item.isMissing || !item.isInSamePlace(as: then) ? .isElsewhere : .isAnother
    }

    /// Runs `decideAboutOtherFiles` for one photo, once the order of the view is up to date. Until then the
    /// photo stays selected, and can't be changed.
    func decideSoon(about then: MediaItem) {
        guard let environment, seenPhotos.beingDecided.insert(then.id).inserted else {
            return
        }
        Task { [weak self] in
            await self?.decideAboutOtherFiles([then], using: environment)
            self?.seenPhotos.beingDecided.remove(then.id)
        }
    }

    /// Lets go of the pictures of other files after a check of their folder, so that the views ask for the
    /// ones that are right now. Without this, the picture of a file that is gone again would stay.
    ///
    /// The items are deselected: what the user saw isn't what they stand for. But if he still sees the
    /// picture, and the check found this very file, the item that stands for it is selected. In all other
    /// cases a label could reach a photo that he never saw.
    ///
    /// A photo that he saw during the check waits for the next one.
    ///
    /// - Parameter noted: The items as they were when their pictures showed other files.
    func decideAboutOtherFiles(_ noted: [MediaItem], using environment: AppEnvironment) async {
        // Another check may have decided meanwhile.
        let noted = noted.filter { seenPhotos.itemWithOtherFile($0.id) == $0 }
        guard !noted.isEmpty, let source = folderContents?.source else {
            return
        }
        let inView = noted.compactMap { then in otherFileInView(of: then.id).map { (then, $0.size) } }
        if !inView.isEmpty {
            // The new item can only be selected once it is in view.
            await orderRefreshTask?.value
            await waitForAnswer(to: filtering.request)
        }
        // First the details that the check has changed. Otherwise the views would ask for the
        // picture of the earlier file once more.
        let generation = itemLoadGeneration
        let (service, store) = (environment.getMediaItems, environment.catalogStore)
        let read = try? await Task.detached(priority: .userInitiated) {
            let items = try service.execute(ids: noted.map(\.id))
            let found = try inView.compactMap { then, size in
                try store.presentItem(inPlaceOf: then, fileSize: size).map { (then.id, $0) }
            }
            return (items: items, inPlace: Dictionary(found) { first, _ in first })
        }.value
        guard let read, let contents = folderContents, contents.source == source else {
            return
        }
        // Also those that may be selected instead.
        let found = read.inPlace.values.filter { contents.loadedItems.needsReading($0.id) }
        guard showItems((read.items + found).filter(contents.includes), readSince: generation) else {
            await decideAboutOtherFiles(noted, using: environment)
            return
        }
        var left: Set<Int64> = []
        for then in noted where seenPhotos.itemWithOtherFile(then.id) == then {
            let isSelected = read.inPlace[then.id].map { selectWhatISee($0, insteadOf: then) }
            if isSelected != true {
                left.insert(then.id)
            }
            seenPhotos.forgetOther(then.id)
            thumbnails.remove(then.id)
        }
        deselectItems(left)
    }

    /// Selects an item that a check found in the place of another one, if it stands for the file that the
    /// user sees there. Returns whether it did.
    private func selectWhatISee(_ other: MediaItem, insteadOf then: MediaItem) -> Bool {
        guard other.id != then.id, let contents = folderContents, contents.includes(other),
              contents.snapshot.itemIDs.contains(other.id) else {
            return false
        }
        // What the window has by now is what counts for the next change.
        guard let now = contents.loadedItems[other.id], case .isWhatISee = decide(about: now, seenAs: then) else {
            return false
        }
        seenPhotos.countAsItIs(now.id)
        // Not for the photo before, whose large picture can still be in memory: what was decided is about its
        // thumbnail then, and the two can be of different files.
        if then.id == selectedItemID, seenPhotos.large?.item.id == then.id {
            seenPhotos.large?.item = now
        }
        changeSelection(byUser: false) { selection, _ in selection.replace(then.id, with: now.id) }
        return true
    }
}

private extension PictureSource {
    var otherFile: SeenFile? {
        if case .anotherFile(let file) = self { file } else { nil }
    }
}
