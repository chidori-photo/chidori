import ChidoriDomain

/// Presentation names for folder sort orders.
enum FolderSortText {
    static func name(for order: FolderSortOrder) -> String {
        switch order {
        case .filename:
            return "Filename"
        case .captureDate:
            return "Capture Date"
        case .dateAdded:
            return "Date Added"
        case .random:
            return "Random"
        }
    }

    /// What VoiceOver says once the photos are in another order.
    static func changed(to order: FolderSortOrder) -> String {
        order == .random ? "New random order" : "Sorted by \(name(for: order).lowercased())"
    }

    /// What VoiceOver reads as the value of the sort menu. Random order also says
    /// how, because the menu shows that only once it is open.
    static func value(
        for order: FolderSortOrder, presetName: String?, includesSubfolders: Bool
    ) -> String {
        guard order == .random else {
            return name(for: order)
        }
        return [
            name(for: order), presetName ?? "custom settings",
            includesSubfolders ? "with subfolders" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}
