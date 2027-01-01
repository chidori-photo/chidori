import Foundation

/// What a tree still knows when its view goes away and is made again, such as after the user hid it:
/// SwiftUI then makes a new `NSOutlineView`, in which nothing is open or selected. What is open also
/// outlasts chidori, if it has a place in the settings.
///
/// Whoever shows the tree keeps it, and does the same for every tree: calls `open` once the catalog is
/// there, `forget` when something was deleted for good, and `saveNow` when chidori quits. A class, so
/// that the tree can write into it without a new update of the view.
@MainActor
final class OutlineMemory<ID: Hashable & Sendable> {
    /// Every node that is open, including those inside a closed one, those that have no children at the
    /// moment, and those that aren't in the tree now, such as a folder that is missing.
    private(set) var openIDs = Set<ID>()
    /// Those of them that may close again by themselves, such as under a drag. They aren't saved.
    private var passingIDs = Set<ID>()
    /// What is saved.
    var lastingIDs: Set<ID> { openIDs.subtracting(passingIDs) }
    /// Whether it knows which nodes are open. Otherwise a tree begins with its top level open.
    private(set) var isInUse = false
    /// The selection that a tree has already shown. What it is in was opened for that, once.
    var shownSelection: [ID]?
    /// The number of the last request that `OutlineTreeController.reveal` followed.
    var lastReveal: Int?
    /// Which nodes the user sees now. The view answers, and without one there are none. Asking when it
    /// matters is safer than keeping a list that every scroll has to update.
    var idsInView: () -> [ID] = { [] }
    /// Opens or closes a node in the view, if there is one. The view sets it, like `idsInView`.
    var followInView: (ID, _ isOpen: Bool) -> Void = { _, _ in }
    /// Closes in the view what was closed here at once, and keeps a node in view. The view sets it too.
    var followClosing: (_ shownID: ID?) -> Void = { _ in }
    /// Tells whoever keeps this that a node was opened or closed, whoever did it.
    var onChange: () -> Void = {}
    /// The same for SwiftUI.
    let revision = OutlineRevision()

    /// Whether the top level is open the first time.
    private let opensTopLevel: Bool
    /// Where it outlasts chidori, or nil to keep it only while chidori runs.
    private let settings: Settings?
    /// Waits before a change is saved, so that many in a row are saved once.
    private let pause: @Sendable () async throws -> Void
    /// The catalog whose IDs these are (`AppEnvironment.catalogFileID`), or nil before one was opened.
    /// That one can have no number, so this is an optional in an optional.
    private var catalog: UInt64??
    /// Set while something isn't saved yet.
    private var waitingSave: Task<Void, Never>?

    /// Reads and writes the saved value. Closures, because only a saved ID has to be `Codable`, and
    /// not every ID of a tree.
    private struct Settings {
        let read: () -> Saved?
        let write: (Saved) -> Void
    }

    /// The IDs mean other things in another catalog.
    fileprivate struct Saved {
        let catalog: UInt64?
        let openIDs: Set<ID>
    }

    /// Keeps it in memory.
    convenience init() {
        self.init(opensTopLevel: true, settings: nil) {}
    }

    private init(opensTopLevel: Bool, settings: Settings?, pause: @escaping @Sendable () async throws -> Void) {
        self.opensTopLevel = opensTopLevel
        self.settings = settings
        self.pause = pause
    }

    // MARK: - What is open

    /// A view shows the tree from now on. These are its top level, which is open unless it is known which
    /// nodes are, or it begins closed.
    func begin(with ids: some Sequence<ID>) {
        guard !isInUse else {
            // The view that would have closed them is gone.
            openIDs.subtract(passingIDs)
            passingIDs = []
            return
        }
        isInUse = true
        if opensTopLevel {
            openIDs = Set(ids)
            changed()
        }
        saveSoon()
    }

    /// Opens or closes nodes for whoever keeps this, also in the view.
    func change(_ ids: some Sequence<ID>, isOpen: Bool) {
        for id in ids {
            if isOpen { setOpen(id) } else { setClosed(id) }
            followInView(id, isOpen)
        }
    }

    /// - Parameter forNow: Whether it may close again by itself. If it was open before, it doesn't.
    func setOpen(_ id: ID, forNow: Bool = false) {
        let isNew = openIDs.insert(id).inserted
        if forNow {
            if isNew { passingIDs.insert(id) }
        } else if passingIDs.remove(id) != nil || isNew {
            saveSoon()
        }
        if isNew { changed() }
    }

    func setClosed(_ id: ID) {
        guard openIDs.remove(id) != nil else {
            return
        }
        if passingIDs.remove(id) == nil { saveSoon() }
        changed()
    }

    /// Everything that is open for the time being stays open.
    func keepAll() {
        guard !passingIDs.isEmpty else {
            return
        }
        passingIDs = []
        saveSoon()
    }

    /// Forgets all others, which are gone for good. Only for a list of everything that there is: a
    /// folder that is missing for now opens again when it is back.
    func forget(allBut ids: some Sequence<ID>) { keepOpen(ids) }

    /// Closes all others for the user, also in the view: what is open inside a closed one too, and what
    /// isn't in the tree now.
    ///
    /// - Parameter shownID: What stays in view, or else the node around it that still has a row.
    func close(allBut ids: some Sequence<ID>, showing shownID: ID?) {
        if keepOpen(ids) { followClosing(shownID) }
    }

    /// - Returns: Whether any others were open.
    @discardableResult
    private func keepOpen(_ ids: some Sequence<ID>) -> Bool {
        let count = openIDs.count
        openIDs.formIntersection(ids)
        passingIDs.formIntersection(openIDs)
        guard openIDs.count != count else {
            return false
        }
        saveSoon()
        changed()
        return true
    }

    private func changed() {
        revision.number += 1
        onChange()
    }

    // MARK: - After chidori was quit

    /// Takes over what was open in this catalog the last time. After a new start or a restored backup,
    /// or if the saved value can't be read, the tree begins as for the first time.
    func open(catalog: UInt64?) {
        guard self.catalog != .some(catalog) else {
            return
        }
        self.catalog = .some(catalog)
        guard let settings else {
            return
        }
        waitingSave?.cancel()
        waitingSave = nil
        let saved = settings.read().flatMap { $0.catalog == catalog ? $0 : nil }
        openIDs = saved?.openIDs ?? []
        passingIDs = []
        isInUse = saved != nil
        shownSelection = nil
        changed()
    }

    private func saveSoon() {
        // Before that, nobody knows which catalog the IDs are from.
        guard settings != nil, catalog != nil, waitingSave == nil else {
            return
        }
        waitingSave = Task { [weak self, pause] in
            try? await pause()
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    /// Saves what isn't saved yet, without waiting. Call it when chidori quits.
    func saveNow() {
        guard let settings, let catalog, let waitingSave else {
            return
        }
        waitingSave.cancel()
        self.waitingSave = nil
        settings.write(Saved(catalog: catalog, openIDs: lastingIDs))
    }
}

extension OutlineMemory.Saved: Codable where ID: Codable {}

extension OutlineMemory where ID: Codable {
    /// A longer value than this isn't read. 48,000 open folders take a third of it.
    private static var byteLimit: Int { 1 << 20 }

    /// Saves it under this key.
    ///
    /// - Parameters:
    ///   - defaults: Nil to keep it in memory.
    ///   - opensTopLevel: Whether the top level is open the first time.
    convenience init(
        savedIn defaults: UserDefaults?, as key: String, opensTopLevel: Bool = true,
        pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) {
        self.init(opensTopLevel: opensTopLevel, settings: defaults.map { defaults in
            Settings {
                defaults.data(forKey: key).flatMap {
                    $0.count <= Self.byteLimit ? try? JSONDecoder().decode(Saved.self, from: $0) : nil
                }
            } write: {
                defaults.set(try? JSONEncoder().encode($0), forKey: key)
            }
        }, pause: pause)
    }
}
