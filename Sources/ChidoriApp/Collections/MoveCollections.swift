import SwiftUI
import ChidoriDomain
import ChidoriServices

/// A place in the menu that moves something in the list of collections.
struct CollectionTarget: Equatable {
    let place: CollectionPlace
    /// It is there now, so this can't be chosen.
    let isCurrent: Bool
}

extension CollectionListState {
    /// Where a smart collection or a collection folder can go, in the order of the list. A folder
    /// can't go into itself or a folder inside it, so those aren't there.
    ///
    /// One where its name is taken is there, because the user would look for it otherwise. Choosing it
    /// says why that doesn't work.
    func targets(for entry: CollectionEntry) -> [CollectionTarget] {
        places.filter { !isInside(entry, $0.folderID) }.map {
            CollectionTarget(place: $0, isCurrent: $0.folderID == entry.folderID)
        }
    }

    /// Whether a drag can put it there.
    func canMove(_ row: CollectionRowID, to folderID: Int64?) -> Bool {
        guard !isAsking, let entry = entry(row) else {
            return false
        }
        return entry.folderID != folderID && !isInside(entry, folderID)
    }

    /// Whether this folder is the one to move, or inside it.
    private func isInside(_ entry: CollectionEntry, _ folderID: Int64?) -> Bool {
        guard case .folder(let moved) = entry else {
            return false
        }
        return tree?.path(ofFolder: folderID).contains { $0.id == moved.id } == true
    }
}

extension AppModel {
    /// Puts a smart collection, or a collection folder with everything in it, into another folder, or
    /// at the top level for nil. What is open stays open, because it is known by its ID.
    ///
    /// The menus and dragging do the same.
    func move(_ row: CollectionRowID, to folderID: Int64?) {
        guard collections.canMove(row, to: folderID), let entry = collections.entry(row),
              let environment, let service = environment.smartCollections else {
            return
        }
        collections.error = nil
        let name = CollectionText.name(entry.name)
        afterEarlierChanges(mayChangePhotos: false) { model in
            do {
                try await model.changeCollections(.move, using: environment) { try service.move(entry, toFolder: folderID) }
                await model.readCollections()
                model.expandsCollections = true
                model.collections.show(row)
                model.say(CollectionText.moved(
                    name, into: folderID.map { CollectionText.path(ofFolder: $0, in: model.collections.tree) }))
            } catch {
                await model.readCollections()
                let why = await model.whyNotChanged(error)
                let reason = CollectionText.whyNotMoved(error, to: folderID, in: model.collections.tree)
                model.fail(.notMoved(name: name, reason: reason ?? why))
            }
        }
    }

    /// The item of a context menu with all places.
    func moveMenuItem(for entry: CollectionEntry) -> OutlineMenuItem {
        let targets = collections.targets(for: entry)
        let isPossible = targets.contains { !$0.isCurrent }
        return OutlineMenuItem(
            title: CollectionText.moveTo, isEnabled: isPossible && !collections.isAsking,
            help: isPossible ? nil : CollectionText.noOtherPlace,
            submenu: targets.map { target in
                OutlineMenuItem(
                    title: target.place.path, isEnabled: !target.isCurrent, isChecked: target.isCurrent
                ) { [weak self] in
                    self?.move(entry.row, to: target.place.folderID)
                }
            })
    }
}

/// The same for the Library menu, about what is highlighted.
struct MoveCollectionMenu: View {
    let model: AppModel

    var body: some View {
        let entry = model.collections.highlightedEntry
        // macOS opens the submenu of a gray item too, so there is always something to read in it.
        let targets = entry.map(model.collections.targets)
            ?? model.collections.places.map { CollectionTarget(place: $0, isCurrent: false) }
        Menu(CollectionText.moveTitle(isFolder: entry?.isFolder == true)) {
            MoveCollectionItems(model: model, targets: targets)
        }
        .disabled(entry == nil || !targets.contains { !$0.isCurrent } || model.collections.isAsking)
    }
}

/// The places in that menu, as a view so that tests can choose one.
struct MoveCollectionItems: View {
    let model: AppModel
    let targets: [CollectionTarget]

    var body: some View {
        ForEach(targets, id: \.place.folderID) { target in
            CheckedItem(target.place.path, isChecked: target.isCurrent) {
                if let row = model.collections.highlighted {
                    model.move(row, to: target.place.folderID)
                }
            }
            .disabled(target.isCurrent)
        }
    }
}

#if DEBUG
#Preview("Move to in the Library menu") {
    let model = PreviewFixtures.makeCollectionsModel()
    model.collections.highlighted = .collection(1)
    return VStack(alignment: .leading) {
        MoveCollectionItems(
            model: model, targets: model.collections.highlightedEntry.map(model.collections.targets) ?? [])
    }
    .padding()
}
#endif
