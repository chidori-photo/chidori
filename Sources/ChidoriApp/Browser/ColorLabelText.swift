import ChidoriDomain

/// Presentation text for shared color labels.
enum ColorLabelText {
    static func name(for label: Label) -> String {
        label.rawValue
    }

    static func labelText(for label: Label?) -> String {
        "No label"
    }

    static func folderDetail(indexState: IndexState, label: Label?) -> String {
        LibrarySummaryText.folderStateText(indexState)
    }
}
