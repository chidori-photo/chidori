import SwiftUI
import ChidoriDomain

/// Doing the last label, rating or keywords again for other photos.
extension AppModel {
    /// What the menu item names (`LastChange.name`).
    var repeatName: String? { lastChange.name(in: keywordTree, labels: labelText) }

    /// What a chosen Repeat does: what it was about when the menu opened, as for the photos
    /// (`photosOfMenuItem`). A text that the user typed before can turn out to add nothing while it is open.
    var changeOfMenuItem: RepeatableChange? { isItemChosenByKey ? lastChange.change : openedMenu.change }

    /// Gives these photos what the user gave to others. It goes the same way as that did, so the
    /// questions, limits, messages and undo are the same.
    func repeatLastChange(_ change: RepeatableChange?, for photos: PhotosMeant) {
        switch change {
        // The item is gray then.
        case nil: break
        case .label(let label)?:
            // Starts now, as for a key (`perform`).
            Task.immediate { await chooseLabel(label, for: photos) }
        case .rating(let rating)?:
            chooseRating(rating, for: photos)
        case .keywords(let added)?:
            repeatKeywords(added, for: photos)
        }
    }

    /// Adds them all, or none. Those that the user has deleted since are left out, as in the title. A
    /// renamed or moved one is still the same, and no second keyword with the same name is created.
    private func repeatKeywords(_ added: KeywordsToRepeat, for photos: PhotosMeant) {
        func names(in tree: KeywordTree?) -> String {
            (tree.map { lastChange.options(of: added, in: $0) } ?? []).compactMap(\.names.last).joined(separator: ", ")
        }
        func refuse(_ error: KeywordActionError, _ tree: KeywordTree?) {
            let names = names(in: tree)
            names.isEmpty ? setKeywordError(error) : sayNotChanged(added: names, error)
        }
        guard let photos = takePhotosToKeyword(photos, orRefuse: { refuse($0, keywordTree) }) else {
            return
        }
        // The change before can be the one that is repeated, and then it is known only now what it added.
        afterEarlierChanges { model in
            guard let catalog = model.environment?.photoKeywords else {
                return
            }
            guard added.keywords != nil else {
                model.noteThatNothingChanged()
                model.setKeywordError(.nothingToRepeat)
                return
            }
            let revision = model.keywordRevision
            let tree: KeywordTree
            do {
                tree = try await Task.detached(priority: .userInitiated) { try catalog.all() }.value
            } catch {
                await model.noteDamage(in: error)
                model.noteThatNothingChanged()
                refuse(KeywordActionError(catalogProblem: error), model.keywordTree)
                return
            }
            model.keepKeywordTree(tree, from: revision)
            let options = model.lastChange.options(of: added, in: tree)
            guard !options.isEmpty else {
                model.noteThatNothingChanged()
                model.setKeywordError(.keywordNotFound)
                return
            }
            let keywords = model.lastChange.keywords(of: added)
            if let name = keywords.lazy.compactMap({ $0.nameElsewhere(in: tree) }).first {
                model.noteThatNothingChanged()
                refuse(.repeatedExistsElsewhere(name.text), tree)
                return
            }
            await model.confirmOrChange(
                .add(options.map(\.choice)), of: photos, asked: added,
                repeated: options.contains(where: \.isNew) ? keywords : [], keepsNumbers: true)
        }
    }
}

/// Edit > Repeat, below Undo and Redo.
public struct RepeatCommand: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(after: .undoRedo) {
            RepeatMenuItem(model: model)
        }
    }
}

/// The item, as a view so that tests can make a menu of it.
struct RepeatMenuItem: View {
    let model: AppModel

    var body: some View {
        let name = model.repeatName
        Button(RepeatText.title(name)) {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) {
                // Holding the key down would only say again and again that nothing changed.
                if !NSApplication.shared.isKeyHeldDown {
                    model.repeatLastChange(model.changeOfMenuItem, for: model.photosOfMenuItem)
                }
            }
        }
        .keyboardShortcut("y")
        .disabled(name == nil || model.isWindowClosed)
    }
}
