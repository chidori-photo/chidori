import Foundation
import ChidoriDomain
import ChidoriServices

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
    static let selectFirst = "Select a photo or video first."
    static let tooMany = "Too many photos and videos are selected to show or change their keywords."

    static func question(_ typed: String) -> String { "" }
    static func spoken(_ option: KeywordOption) -> String { "" }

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

    /// Reads the keywords of these photos, if the panel is still about them.
    ///
    /// The panel calls this for each new selection and cancels the call before. A read
    /// that has started can't be interrupted, and a huge selection takes a second or
    /// more. So only one runs at a time, and of those that wait only the newest starts.
    /// Otherwise going through photos quickly would keep the catalog busy.
    func readKeywords(of itemIDs: Set<Int64>) async {
        _ = await keywordRead?.value
        guard !Task.isCancelled, itemIDs == itemsForKeywords, !itemIDs.isEmpty,
              let keywords = environment?.photoKeywords else {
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
        showKeywords(await read.value, from: read)
    }

    /// Shows what a read found. If the selection is another one by now, `shownKeywords`
    /// leaves it out.
    func showKeywords(_ keywords: SelectionKeywords, from read: Task<SelectionKeywords, Never>) {
        // A newer read has begun. What this one found may be from before a change.
        guard keywordRead == read else {
            return
        }
        selectionKeywords = keywords
    }

    /// The title of its menu item.
    var rightPanelTitle: String { showsRightPanel ? "Hide Right Panel" : "Show Right Panel" }

    func toggleRightPanel() {
        if showsRightPanel {
            panels?.rightPanelWillHide()
            showsRightPanel = false
            panels?.rightPanelDidHide()
        } else {
            panels?.rightPanelWillShow()
            showsRightPanel = true
        }
    }
}
