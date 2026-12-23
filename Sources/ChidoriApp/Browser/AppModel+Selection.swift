import ChidoriDomain

/// Stub: only one item can be selected.
extension AppModel {
    var selection: MediaSelection {
        get { MediaSelection(selectedItemID) }
        set { selectedItemID = newValue.activeID }
    }

    func toggleItem(_ itemID: Int64) { selectItem(itemID) }
    func extendSelection(to itemID: Int64) { selectItem(itemID) }
    func selectAllItems(activating candidate: Int64?) {}
}

enum SelectionText {
    static func count(_ count: Int) -> String { "\(count.formatted()) selected" }
    static func announcement(_ selection: MediaSelection, activeName: String?) -> String { "" }
}
