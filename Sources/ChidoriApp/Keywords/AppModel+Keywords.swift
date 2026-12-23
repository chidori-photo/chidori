import Foundation
import ChidoriDomain
import ChidoriServices
import SwiftUI

/// The keywords of some photos, as the panel on the right shows them.
struct SelectionKeywords: Equatable, Sendable {
    struct Entry: Identifiable, Equatable, Sendable {
        /// The keyword's ID.
        let id: Int64
        /// With the keywords it is in, as in `Italy > Rome`.
        let path: String
        /// How many of the photos have it.
        let count: Int
    }

    /// The photos these are the keywords of.
    let itemIDs: Set<Int64>
    /// Sorted by path. Nil if the catalog couldn't be read.
    let entries: [Entry]?

    init(itemIDs: Set<Int64>, counts: [Int64: Int], tree: KeywordTree) {
        self.itemIDs = itemIDs
        entries = counts.map { id, count in
            Entry(id: id, path: tree.path(of: id).map(\.name.text).joined(separator: " > "), count: count)
        }
        // `localizedStandardCompare` sorts names as Finder does.
        .sorted {
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    init(notReadFor itemIDs: Set<Int64>) {
        self.itemIDs = itemIDs
        entries = nil
    }
}

/// What the panel says.
enum KeywordText {
    static let nothingSelected = "No photo selected"
    static let noKeywords = "No keywords"
    static let notRead = "Couldn't read the keywords."

    /// Beside a keyword, or nil for a single photo.
    static func share(_ count: Int, of total: Int) -> String? {
        guard total > 1 else {
            return nil
        }
        return count == total ? "All \(total.formatted())" : "\(count.formatted()) of \(total.formatted())"
    }

    /// What VoiceOver reads for a keyword.
    static func spoken(_ entry: SelectionKeywords.Entry, of total: Int) -> String {
        guard total > 1 else {
            return entry.path
        }
        return entry.count == total
            ? "\(entry.path), on all \(total.formatted()) photos and videos"
            : "\(entry.path), on \(entry.count.formatted()) of \(total.formatted()) photos and videos"
    }
}

/// The panel on the right and the keywords in it.
extension AppModel {
    /// The photos that the panel is about: the selection, but in Loupe view only the
    /// photo shown. Color labels go to the same ones.
    var itemsForKeywords: Set<Int64> { itemsToLabel.itemIDs }

    /// The keywords of `itemsForKeywords`, or nil while they are being read. Those of
    /// the photos before are never shown for others.
    var shownKeywords: SelectionKeywords? {
        selectionKeywords.flatMap { $0.itemIDs == itemsForKeywords ? $0 : nil }
    }

    /// Reads the keywords of the photos that the panel is about.
    ///
    /// The panel calls this for each new selection and cancels the call before. A read
    /// that has started can't be interrupted, and a huge selection takes a second or
    /// more. So only one runs at a time, and of those that wait only the newest starts.
    /// Otherwise going through photos quickly would keep the catalog busy.
    func readSelectionKeywords() async {
        _ = await keywordRead?.value
        let itemIDs = itemsForKeywords
        guard !Task.isCancelled, !itemIDs.isEmpty, let keywords = environment?.photoKeywords else {
            return
        }
        let read = Task.detached(priority: .userInitiated) {
            do {
                return SelectionKeywords(
                    itemIDs: itemIDs,
                    counts: try keywords.counts(ofSelection: itemIDs),
                    tree: try keywords.all()
                )
            } catch {
                return SelectionKeywords(notReadFor: itemIDs)
            }
        }
        keywordRead = read
        // If the selection is another one by now, `shownKeywords` doesn't show these.
        selectionKeywords = await read.value
    }

    /// The title of its menu item.
    var rightPanelTitle: String { showsRightPanel ? "Hide Right Panel" : "Show Right Panel" }

    func toggleRightPanel() {
        if showsRightPanel {
            panels?.rightPanelWillHide()
        } else {
            panels?.rightPanelWillShow()
        }
        // Without sliding. When a slide ends, SwiftUI sets `showsRightPanel` to what the
        // slide led to, and F8 pressed meanwhile would have no effect.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showsRightPanel.toggle()
        }
    }
}
