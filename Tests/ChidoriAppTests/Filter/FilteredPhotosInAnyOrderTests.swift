// Scenarios: features/browsing/filtered-photos-stay.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What the catalog has of a photo.
private struct SimplePhoto: Equatable {
    var label: ChidoriDomain.Label?
    var rating = Rating.unrated
    var hasRome = false
}

/// The file behind an item. Each one that is saved here has its own size and time.
private struct SimpleFile: Equatable {
    let size: Int64
    let modifiedAt: Int64

    init(_ item: MediaItem) { (size, modifiedAt) = (item.fileSize, item.modifiedAt) }
}

private struct SimpleFilter: Equatable {
    var labels: Set<ChidoriDomain.Label?> = []
    var needsThreeStars = false
    var needsRome = false

    var isEmpty: Bool { self == SimpleFilter() }

    func fits(_ photo: SimplePhoto) -> Bool {
        (labels.isEmpty || labels.contains(photo.label)) && (!needsRome || photo.hasRome)
            && (!needsThreeStars || photo.rating == .stars(.three))
    }
}

/// What I should see, from what I did alone. It knows nothing of the program, not even what that
/// shows, and says when something is asked and when that is answered.
///
/// Photos come and go only when I ask for it, or because they are new or gone.
private struct SimpleWindow {
    typealias Step = [Int64: (before: SimplePhoto, after: SimplePhoto)]

    /// Something I asked for: another filter, another order, other folders, or Update.
    struct Request {
        var filter: SimpleFilter
        /// What the catalog had then.
        var photos: [Int64: SimplePhoto]
        var folder: [Int64]
        var fails: Bool
    }

    var photos: [Int64: SimplePhoto]
    /// The files that the catalog has now.
    var files: [Int64: SimpleFile] = [:]
    /// Those of the selected photos as I saw them when I selected them, or as they were when one was
    /// selected for me. What I change is for these, and for no others.
    var chosen: [Int64: SimpleFile] = [:]
    /// Selected ones that may not be selected anymore, once the window has seen their new file.
    var uncertain: Set<Int64> = []
    /// Photos of which I may still see the file from before. If one is selected for me, it may be deselected
    /// again once I see the new one.
    var outdated: Set<Int64> = []
    /// What I chose, also before I see it.
    var order: FolderSortOrder
    var showsSubfolders = false
    /// All photos of the folder in this order, as the catalog has them now.
    var folder: [Int64] {
        didSet {
            // One that is there needs nothing in its place, now or later.
            replacements = replacements.filter { !folder.contains($0.key) && folder.contains($0.value) }
        }
    }
    var filter = SimpleFilter()
    var shown: [Int64]
    /// The photos that the ones in view were chosen from. Any other is new to me.
    var known: Set<Int64>
    var selected: Set<Int64> = []
    var active: Int64?
    var undo: [Step] = []
    var redo: [Step] = []
    var request: Request?
    /// Whether something came into the folder or left it that I don't see yet.
    var isOutdated = false
    /// What stands for photos that are gone and that I still see.
    var replacements: [Int64: Int64] = [:]
    /// Whether I asked for another order or other folders, and didn't get them.
    var missesOrder = false
    /// The filter that a message says something about.
    var failed: SimpleFilter?

    init(folder: [Int64], order: FolderSortOrder, photos: [Int64: SimplePhoto]) {
        (self.folder, self.order, self.photos, shown, known) = (folder, order, photos, folder, Set(folder))
    }

    var fitting: [Int64] { folder.filter { filter.fits(photos[$0]!) } }
    var changes: [Int] {
        filter.isEmpty ? [0, 0]
            : [Set(shown).subtracting(fitting).count, Set(fitting).subtracting(shown).count]
    }

    // MARK: What I do

    mutating func select(_ photo: Int64) { (selected, active) = ([photo], photo) }

    mutating func selectAll() {
        selected = Set(shown)
        active = active ?? shown.first
    }

    mutating func selectRange(to end: Int64) {
        let (from, to) = (shown.firstIndex(of: active!)!, shown.firstIndex(of: end)!)
        selected = Set(shown[min(from, to)...max(from, to)])
    }

    /// Another file is saved in the place of a photo.
    mutating func save(_ file: SimpleFile, inPlaceOf photo: Int64) {
        files[photo] = file
        outdated.insert(photo)
        if selected.contains(photo) { uncertain.insert(photo) }
    }

    mutating func change(_ targets: Set<Int64>, _ edit: (inout SimplePhoto) -> Void) {
        var step: Step = [:]
        for id in targets {
            let before = photos[id]!
            edit(&photos[id]!)
            if photos[id] != before { step[id] = (before, photos[id]!) }
        }
        if !step.isEmpty {
            undo.append(step)
            redo = []
        }
    }

    mutating func takeBack() {
        guard let step = undo.popLast() else { return }
        for (id, photo) in step { photos[id] = photo.before }
        redo.append(step)
    }

    mutating func doAgain() {
        guard let step = redo.popLast() else { return }
        for (id, photo) in step { photos[id] = photo.after }
        undo.append(step)
    }

    /// - Parameter filter: Nil for the one that I chose last.
    mutating func ask(for filter: SimpleFilter? = nil, fails: Bool) {
        request = Request(filter: filter ?? request?.filter ?? self.filter, photos: photos, folder: folder, fails: fails)
        if filter != nil { failed = nil }
        isOutdated = false
    }

    // MARK: What the program answers

    mutating func answer() {
        guard let request else {
            if isOutdated { refresh() }
            return
        }
        self.request = nil
        if request.fails {
            failed = request.filter
            // Without a filter, nothing had to be searched.
            if filter.isEmpty { showWhatFits() }
            // What came while I asked for one thing after the other isn't lost.
            if !missesOrder, known != Set(folder) { isOutdated = true }
        } else {
            filter = request.filter
            show(request.folder.filter { filter.fits(request.photos[$0]!) }, among: request.folder)
            missesOrder = false
            if failed == filter { failed = nil }
        }
        if isOutdated { refresh() }
    }

    private mutating func showWhatFits() {
        show(fitting, among: folder)
        missesOrder = false
        replacements = [:]
        if failed == filter { failed = nil }
    }

    /// After indexing or a check.
    private mutating func refresh() {
        isOutdated = false
        guard !missesOrder, !filter.isEmpty else {
            showWhatFits()
            return
        }
        var inView = Set(shown)
        for (old, new) in replacements where inView.contains(old) { inView.insert(new) }
        inView.formUnion(fitting.filter { !known.contains($0) })
        show(folder.filter(inView.contains), among: folder)
        replacements = [:]
    }

    /// The selection stays, without what is gone. If nothing is left of it, the next photo is
    /// selected, or else the last one before it.
    private mutating func show(_ new: [Int64], among all: [Int64]) {
        let old = shown
        (shown, known) = (new, Set(all))
        guard let before = active else { return }
        let gone = selected.subtracting(new)
        selected.subtract(gone)
        for photo in gone {
            if let other = replacements[photo], new.contains(other) {
                selected.insert(other)
                chosen[other] = chosen[photo]
                if uncertain.contains(photo) || files[other] != chosen[other] { uncertain.insert(other) }
                if photo == before { active = other }
            }
        }
        if active == before, gone.contains(before) {
            active = Self.nearest(to: before, in: old, among: selected)
            // Not if the photo has left the folder.
            if selected.isEmpty, let next = Self.nearest(to: before, in: all, among: Set(new)) {
                select(next)
                chosen[next] = files[next]
                if !gone.isDisjoint(with: uncertain) || outdated.contains(next) { uncertain.insert(next) }
            }
        }
    }

    static func nearest(to photo: Int64, in order: [Int64], among some: Set<Int64>) -> Int64? {
        guard let index = order.firstIndex(of: photo) else { return nil }
        return order[index...].first(where: some.contains) ?? order[..<index].last(where: some.contains)
    }
}

private struct FixedRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func happens(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
}

/// Does the same in the program and in the simple window, and compares them.
@MainActor
private final class RandomUser {
    let browser: ShuffledBrowser
    let probe: FilterProbe
    let rome: Int64
    var random: FixedRandom
    var window: SimpleWindow
    var log: [String] = []
    private typealias Change = (photos: Set<Int64>, chosen: [Int64: SimpleFile], edit: (inout SimplePhoto) -> Void)
    /// What I changed. Checks leave these alone, because undo would then leave them out.
    var mine: Set<Int64> = []
    /// The one that a check reported last as replaced, although it was in its place.
    var stayed: Int64?
    /// Where the photos were that have gone.
    var gone: [Int64: (folder: Folder, name: String)] = [:]
    /// Whether a photo was selected for me, which I may not have seen before.
    var hasUnseenPhoto = false
    var number = 0
    /// Holds what the filter found, as in a very large view.
    var answer: AppTestGate?
    /// Holds my changes, as while an earlier one is being saved.
    var line: AppTestGate?
    var updates: [Task<Void, Never>] = []
    var counts: [String: Int] = [:]

    var model: AppModel { browser.model }

    init(seed: UInt64) async throws {
        let order: FolderSortOrder = seed.isMultiple(of: 4) ? .random : .filename
        browser = try await ShuffledBrowser(order: order)
        browser.comparison.wait = { _ in }
        rome = try browser.add("Rome", to: [try browser.ids(in: browser.other)[0]])
        probe = try #require(browser.model.probeFilter())
        random = FixedRandom(state: seed)
        let photos = try browser.ids(in: browser.trip) + browser.ids(in: browser.day)
        window = SimpleWindow(
            folder: try await browser.folderInOrder(order, showsSubfolders: false), order: order,
            photos: Dictionary(uniqueKeysWithValues: photos.map { ($0, SimplePhoto()) }))
        for photo in photos { window.files[photo] = SimpleFile(try browser.item(photo)) }
        await model.readKeywordTree()
    }

    func remove() {
        answer?.open()
        line?.open()
        browser.remove()
    }

    private func pick<T>(_ choices: [T]) -> T? { choices.randomElement(using: &random) }

    private func note(_ text: String) {
        log.append(text)
        counts[String(text.prefix { $0 != " " }), default: 0] += 1
    }

    // MARK: Steps

    func select() async {
        guard let photo = pick(window.shown) else { return }
        // Chidori asks before it changes several photos that I never saw.
        let photos = window.shown.filter(window.folder.contains)
        model.loadItemsIfNeeded(ids: photos)
        await waitUntil { photos.allSatisfy { self.model.folderContents?.loadedItems[$0] != nil } }
        await waitForReads()
        if hasUnseenPhoto {
            model.selectItem(nil)
            model.selectItem(photo)
            window.select(photo)
            hasUnseenPhoto = false
        }
        forgetOtherFiles()
        switch Int.random(in: 0..<4, using: &random) {
        case 0:
            model.selectAllItems(activating: nil)
            window.selectAll()
            note("all")
        case 1:
            model.selectItem(photo)
            window.select(photo)
            // The second one moves the end of the range.
            for _ in 0..<2 {
                let end = pick(window.shown)!
                model.extendSelection(to: end)
                window.selectRange(to: end)
                note("range \(photo)-\(end)")
            }
        default:
            model.selectItem(photo)
            window.select(photo)
            note("select \(photo)")
        }
        // Chidori can't read one that isn't in the folder anymore. If it comes back, it is still one
        // that nobody saw.
        hasUnseenPhoto = !window.selected.isSubset(of: window.folder)
        await noteChosen()
    }

    /// Selected again, a photo counts as I see it then.
    private func forgetOtherFiles() {
        guard !window.uncertain.isEmpty else { return }
        model.selectItem(nil)
        (window.selected, window.active, window.uncertain) = ([], nil, [])
    }

    /// What the window shows of the selected photos is what I choose. It doesn't have to be what the
    /// catalog has. What it doesn't show, it reads now.
    private func noteChosen() async {
        for photo in window.selected {
            let file = model.folderContents?.loadedItems[photo].map(SimpleFile.init) ?? window.files[photo]
            window.chosen[photo] = file
            if file != window.files[photo] { window.uncertain.insert(photo) }
        }
        await waitForReads()
    }

    /// Until the window has read all that it wants to know of the photos.
    private func waitForReads() async {
        await waitUntil { self.model.queuedItemLoadIDs.isEmpty && self.model.pendingItemLoads.isEmpty }
        _ = await model.photosToChange.details().items
    }

    /// Returns what it does once it is saved, or nil if there was nothing to press a key for.
    private func press() async -> Change? {
        // Also for one that was selected for me, but it asks about several of those.
        if window.selected.isEmpty || random.happens(60) || hasUnseenPhoto && window.selected.count > 1 { await select() }
        let photos = window.selected
        // A change to one that is gone is refused. That is what RefusedChangeTests are about.
        guard !photos.isEmpty, photos.isSubset(of: window.folder) else { return nil }
        let edit: (inout SimplePhoto) -> Void
        switch Int.random(in: 0..<4, using: &random) {
        case 0, 1:
            let label = pick([nil, .red, .blue] as [ChidoriDomain.Label?])!
            Task.immediate { await model.setSelectedItemLabel(label) }
            edit = { $0.label = label }
            note("label \(label.map { "\($0)" } ?? "none") \(photos.sorted())")
        case 2:
            let rating = random.happens(60) ? Rating.stars(.three) : .unrated
            model.rateSelectedPhotos(rating)
            edit = { $0.rating = rating }
            note("rate \(rating) \(photos.sorted())")
        default:
            let adds = random.happens(60)
            model.changeSelectedKeyword(adds ? .add([.existing(rome)]) : .remove(rome))
            edit = { $0.hasRome = adds }
            note("rome \(adds) \(photos.sorted())")
        }
        return (photos, window.chosen, edit)
    }

    func change() async throws {
        if let change = await press() { try await finish(change) }
    }

    private func otherFiles(of change: Change) -> Set<Int64> {
        change.photos.filter { window.files[$0] != change.chosen[$0] }
    }

    /// The only rule: a change reaches only the files that I chose, or nothing at all.
    private func finish(_ change: Change) async throws {
        let others = otherFiles(of: change)
        guard !others.isEmpty else {
            try await waitUntilSaved()
            mine.formUnion(change.photos)
            window.change(change.photos, change.edit)
            return
        }
        note("refused \(others.sorted())")
        window.folder = try await browser.folderInOrder(window.order, showsSubfolders: window.showsSubfolders)
        window.isOutdated = true
        try await openAnswer(afterRefusal: true)
        try #require(others.isDisjoint(with: model.selection.itemIDs), steps)
    }

    /// Whether another file takes over the item. If it has a label, a rating or a keyword, the file gets
    /// a new item instead. That is what the tests of the catalog are about. Undo leaves out those of mine.
    private func canHaveAnotherFile(_ photo: Int64) -> Bool {
        window.folder.contains(photo) && !mine.contains(photo) && window.photos[photo] == SimplePhoto()
    }

    private func saveAnotherFile(inPlaceOf photo: Int64) throws {
        number += 1
        try browser.saveAnotherFile(Int64(number), inPlaceOf: photo)
        window.save(SimpleFile(try browser.item(photo)), inPlaceOf: photo)
        note("another file \(photo)")
    }

    func takeBack() async {
        let isUndo = random.happens(65)
        await model.takeBack(isUndo ? .undo : .redo).value
        if isUndo { window.takeBack() } else { window.doAgain() }
        note(isUndo ? "undo" : "redo")
    }

    /// Indexing or a check finds something.
    func check() async throws {
        number += 1
        let others = window.folder.filter { !mine.contains($0) && !window.selected.contains($0) }
        switch Int.random(in: 0..<9, using: &random) {
        case 0, 1:
            note("new \(try addPhoto())")
        case 2:
            // Often the one that stayed before. Nothing may take its place now.
            let before = stayed.flatMap { window.folder.contains($0) && random.happens(70) ? $0 : nil }
            guard let photo = before ?? pick(window.folder), window.folder.count > 6 else { return }
            try takeAway(photo)
            note("gone \(photo)")
        case 3, 4:
            // Another item stands for the photo that I selected. Checks tell only about those.
            guard window.request == nil || random.happens(50), let photo = pick(window.shown) else { return }
            forgetOtherFiles()
            model.selectItem(photo)
            window.select(photo)
            // Its details may not be loaded.
            hasUnseenPhoto = true
            await noteChosen()
            let known = others.filter { $0 != photo && !window.replacements.values.contains($0) }
            let other = try pick(known).flatMap { random.happens(50) ? $0 : nil } ?? addPhoto()
            // The check then recognizes that one.
            if random.happens(15), canHaveAnotherFile(photo) { try saveAnotherFile(inPlaceOf: photo) }
            // Or it is in its place again by the time the window looks.
            let isGone = random.happens(70)
            if isGone { try takeAway(photo) } else { stayed = photo }
            try browser.report(other, for: photo)
            window.save(SimpleFile(try browser.item(other)), inPlaceOf: other)
            window.replacements[photo] = other
            note("replaced \(photo) by \(other)\(isGone ? "" : ", but there")")
            if random.happens(15), window.photos[other] == SimplePhoto() { try saveAnotherFile(inPlaceOf: other) }
        case 5:
            // Rather one that I still see and that another one stands for. Checks don't know what I
            // changed, so undo wouldn't find those of mine in their place.
            let known = gone.keys.filter { !mine.contains($0) }.sorted()
            let waiting = known.filter { window.replacements[$0] != nil }
            guard let photo = pick(waiting.isEmpty ? known : waiting), let place = gone.removeValue(forKey: photo) else {
                return
            }
            try browser.move(photo, to: place.folder, as: place.name)
            note("\(waiting.isEmpty ? "back" : "back-replaced") \(photo)")
        case 6, 7:
            // Rather one that I selected, or that is about to be.
            let known = window.folder.filter(canHaveAnotherFile)
            let relevant = known.filter { window.selected.contains($0) || window.replacements.values.contains($0) }
            guard let photo = pick(relevant.isEmpty || random.happens(30) ? known : relevant) else { return }
            try saveAnotherFile(inPlaceOf: photo)
            // In another order it would have another place now.
            if ![.captureDate, .dateModified].contains(window.order), random.happens(40) {
                note("unnoticed")
                return
            }
        default:
            guard let photo = pick(others) else { return }
            let label = pick([nil, .red] as [ChidoriDomain.Label?])!
            try browser.label(label, [photo])
            window.photos[photo]!.label = label
            note("found \(photo) \(label.map { "\($0)" } ?? "none")")
        }
        await model.refreshLibrary()
        window.folder = try await browser.folderInOrder(window.order, showsSubfolders: window.showsSubfolders)
        window.isOutdated = true
    }

    private func takeAway(_ photo: Int64) throws {
        let item = try browser.item(photo)
        gone[photo] = (item.folderID == browser.day.id ? browser.day : browser.trip, item.displayName)
        try browser.move(photo, to: browser.other)
    }

    private func addPhoto() throws -> Int64 {
        let folder = window.showsSubfolders && random.happens(50) ? browser.day : browser.trip
        let before = Set(try browser.ids(in: folder))
        try browser.save(Int64(number), as: "\(random.happens(50) ? "a" : "x")\(number).jpg", in: folder)
        let new = try #require(Set(try browser.ids(in: folder)).subtracting(before).first)
        let label = pick([nil, .red] as [ChidoriDomain.Label?])!
        if label != nil { try browser.label(label, [new]) }
        window.photos[new] = SimplePhoto(label: label)
        window.files[new] = SimpleFile(try browser.item(new))
        return new
    }

    /// - Parameters:
    ///   - isHeld: Whether the answer waits until `openAnswer`.
    func ask(isHeld: Bool, fails: Bool) async throws {
        var filter = window.request?.filter ?? window.filter
        var kind = pick(["filter", "filter", "update", "order", "switch"])!
        let canUpdate = window.request == nil && !window.missesOrder && window.changes != [0, 0]
        if canUpdate, random.happens(30) { kind = "update" }
        if kind == "update", !canUpdate { kind = "filter" }
        if let failed = window.failed, random.happens(40) { (kind, filter) = ("again", failed) }
        if kind == "filter" {
            let before = filter
            repeat {
                filter = SimpleFilter(
                    labels: Set(([nil, .red, .blue] as [ChidoriDomain.Label?]).filter { _ in random.happens(50) }),
                    needsThreeStars: random.happens(10), needsRome: random.happens(15))
            } while filter == before
        }
        // Without a filter there is no search.
        let searches = !filter.isEmpty
        // If it is the one in view, nobody knows whether it would have changed anything.
        let (isHeld, fails) = (isHeld && searches, fails && searches && (kind != "filter" || filter != window.filter))
        let last = answer
        if isHeld {
            answer = AppTestGate()
            probe.holdNextSearch(with: answer!)
        }
        if fails { probe.failNextSearch() }
        let count = probe.searches.count
        switch kind {
        case "filter":
            model.setFilter(MediaFilter(
                keywordIDs: filter.needsRome ? [rome] : [], labels: filter.labels,
                rating: filter.needsThreeStars ? .atLeast(.three) : nil))
        case "again": model.tryFilterAgain()
        case "update": updates.append(Task.immediate { await self.model.updatePhotos() })
        case "order":
            if window.order == .random, random.happens(50) {
                await model.reshuffleCurrentFolder()
            } else {
                window.order = pick(FolderSortOrder.allCases.filter { $0 != window.order })!
                await model.setFolderSortOrder(window.order)
            }
        default:
            window.showsSubfolders.toggle()
            await model.setShowsSubfolders(window.showsSubfolders)
        }
        note("\(kind)\(isHeld ? "-held" : "")\(fails ? "-fails" : "") \(kind == "filter" ? "\(filter)" : "")")
        if searches {
            await waitUntil { self.probe.searches.count > count }
        }
        last?.open()
        window.folder = try await browser.folderInOrder(window.order, showsSubfolders: window.showsSubfolders)
        window.ask(for: kind == "order" || kind == "switch" ? nil : filter, fails: fails)
        if kind == "order" || kind == "switch" { window.missesOrder = true }
        if !isHeld { try await openAnswer() }
    }

    /// - Parameter afterRefusal: Then the window reads the photos again, which waits for the filter.
    func openAnswer(afterRefusal: Bool = false) async throws {
        answer?.open()
        answer = nil
        if afterRefusal {
            await waitUntil { self.model.runningChangeCount == 0 && self.model.canChangePhotos }
        }
        await settle()
        let selected = window.selected
        window.answer()
        hasUnseenPhoto = hasUnseenPhoto || !window.selected.isSubset(of: selected)
        try await compare()
    }

    private func settle() async {
        await model.waitForFilter()
        for update in updates { await update.value }
        updates = []
        await waitForReads()
        await waitUntil { !self.browser.comparison.isUpdating }
        await browser.finishComparing()
        await model.waitForFilter()
    }

    /// One thing after the other, or several while an answer or an earlier change is still on its way.
    func goOn() async throws {
        guard random.happens(45) else {
            switch Int.random(in: 0..<10, using: &random) {
            case 0: await select()
            case 1..<5: try await change()
            case 5: await takeBack()
            case 6..<8: try await check()
            default: try await ask(isHeld: false, fails: random.happens(20))
            }
            try await openAnswer()
            return
        }
        var save: Change?
        if window.selected.isSubset(of: window.folder), !window.shown.isEmpty, random.happens(30) {
            let gate = AppTestGate()
            line = gate
            model.afterEarlierChanges { _ in await gate.wait() }
            save = await press()
            if save == nil {
                // Nothing else opens it then.
                gate.open()
                line = nil
            } else {
                note("waits")
            }
        }
        let isEarly = random.happens(50)
        let fails = random.happens(30)
        try await ask(isHeld: random.happens(80), fails: fails)
        guard let save else {
            for _ in 0..<Int.random(in: 0..<4, using: &random) {
                switch Int.random(in: 0..<10, using: &random) {
                case 0: await select()
                case 1..<5: try await change()
                case 5: await takeBack()
                case 6..<8: try await check()
                default: try await ask(isHeld: random.happens(70), fails: random.happens(30))
                }
                if window.request != nil { try await compare(isSettled: false) } else { try await openAnswer() }
            }
            try await openAnswer()
            return
        }
        if random.happens(20), let photo = pick(save.photos.sorted()), canHaveAnotherFile(photo) {
            try saveAnotherFile(inPlaceOf: photo)
        }
        if !otherFiles(of: save).isEmpty {
            line?.open()
            line = nil
            try await finish(save)
            return
        }
        if fails || !isEarly { try await openAnswer() }
        // A message about the filter in view goes if all photos fit for a moment between two changes.
        // Whether a comparison sees that depends on its pace, so there is only one then.
        let more = random.happens(40) && window.failed != window.filter ? await press() : nil
        line?.open()
        line = nil
        try await waitUntilSaved()
        note("saved")
        try await finish(save)
        // What I asked for right after a change knows it, unless I changed others since.
        if more == nil, !fails { window.ask(fails: false) }
        if let more { try await finish(more) }
        try await openAnswer()
    }

    private func waitUntilSaved() async throws {
        await waitUntil { self.model.runningChangeCount == 0 || !self.model.canChangePhotos }
        try #require(model.runningChangeCount == 0, steps)
    }

    // MARK: The comparison

    private var steps: Comment { Comment(rawValue: "after\n\(log.suffix(30).joined(separator: "\n"))") }

    func compare(isSettled: Bool = true) async throws {
        await waitForReads()
        let catalog = try #require(browser.store.base as? any FilterCatalog)
        let photosWithRome = try await catalog.itemIDs(
            matching: MediaFilter(keywordIDs: [rome]), in: Population(folderID: browser.trip.id, includesSubfolders: true))
        let photos = window.folder.filter { !photosWithRome.contains($0) == window.photos[$0]!.hasRome }
        try #require(photos.isEmpty, "Rome, \(photos) \(steps)")
        for item in try browser.store.base.mediaItems(ids: window.folder) {
            let photo = window.photos[item.id]!
            try #require(item.colorLabel == photo.label && item.rating == photo.rating, "\(item.id) \(steps)")
        }
        try #require(browser.shown == window.shown, steps)
        let selection = model.selection
        if !window.uncertain.isEmpty {
            // When the window sees another file depends on what it reads.
            try #require(window.selected.symmetricDifference(selection.itemIDs).isSubset(of: window.uncertain), steps)
            (window.selected, window.active) = (selection.itemIDs, selection.activeID)
        }
        try #require(selection.itemIDs == window.selected && selection.activeID == window.active,
            "\(selection), not \(window.selected) \(window.active ?? 0) \(steps)")
        try #require(model.canChangePhotos, steps)
        let loadedItems = try #require(model.folderContents).loadedItems
        window.outdated = window.outdated.filter { photo in
            loadedItems[photo].map { SimpleFile($0) != window.files[photo] } == true
        }
        guard isSettled else { return }
        try #require(Set(window.folder) == Set(try #require(model.folderContents).allItems.itemIDs), steps)
        // A comparison finds that out as well.
        if window.failed == window.filter, !window.missesOrder, window.changes == [0, 0] { window.failed = nil }
        try #require(model.filterFailureText == window.failed.map {
            $0 == window.filter ? FilterText.notUpdated : FilterText.failed
        }, steps)
        guard !window.missesOrder else { return }
        try #require(
            window.filter.isEmpty || browser.changes == window.changes, "\(browser.changes), not \(window.changes) \(steps)")
        try #require(model.canUpdatePhotos == (window.changes != [0, 0]), steps)
        counts["offers", default: 0] += model.canUpdatePhotos ? 1 : 0
    }
}

@MainActor
extension ShuffledBrowser {
    /// The photos of the folder as the catalog sorts them. Nobody can say what a shuffle does, so
    /// that is taken as the program has it.
    fileprivate func folderInOrder(_ order: FolderSortOrder, showsSubfolders: Bool) async throws -> [Int64] {
        guard let order = order.stored else {
            return try #require(model.folderContents).allItems.itemIDs
        }
        return showsSubfolders ? try await sortedOrder(of: trip, order)
            : try environment.catalogStore.mediaItemIDs(inFolder: trip.id, sortedBy: order)
    }

    /// How many photos no longer fit, and how many others do.
    var changes: [Int] { [comparison.changes?.leavingCount ?? 0, comparison.changes?.arrivingCount ?? 0] }
}

/// Also while the filter is still looking, while an earlier change is still being saved, and after a
/// search that failed.
@MainActor
// The next three fail if a change could reach another file than the one that I chose, and the last one if
// another item could take the place of a photo that is there.
@Test(arguments: Array(1...12) + [29, 46, 49, 110] as [UInt64])
func inAnyOrderOfChangesTheViewIsThatOfASimpleModel(seed: UInt64) async throws {
    let user = try await RandomUser(seed: seed)
    defer { user.remove() }
    for _ in 0..<100 { try await user.goOn() }
    #expect(user.counts["offers", default: 0] > 0, "something was offered: \(user.counts)")
}
