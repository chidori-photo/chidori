import ChidoriDomain

/// What the window and VoiceOver say about the order of the photos, and about those in
/// subfolders.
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

    /// The switch in the toolbar and the View menu.
    static let showsSubfolders = "Show Photos in Subfolders"

    /// In the details of the open folder.
    static let includesSubfolders = "Includes photos from subfolders"

    /// What VoiceOver says once the photos are there.
    static func changed(from old: OrderChoice, to new: OrderChoice, isReshuffled: Bool) -> String {
        let hasSubfoldersNow = new.showsSubfolders && !old.showsSubfolders
        let isShuffled = new.sortOrder == .random
            && (isReshuffled || old.sortOrder != .random || old.shuffleSettings != new.shuffleSettings)
        if isShuffled || old.sortOrder != new.sortOrder {
            let order = isShuffled ? "New random order" : "Sorted by \(name(for: new.sortOrder).lowercased())"
            return hasSubfoldersNow ? "\(order), with photos in subfolders" : order
        }
        return new.showsSubfolders ? "Showing photos in subfolders" : "No longer showing photos in subfolders"
    }

    /// What VoiceOver reads as the value of the sort menu. Random order also says
    /// how, because the menu shows that only once it is open.
    static func value(for order: FolderSortOrder, presetName: String?) -> String {
        order == .random ? "\(name(for: order)), \(presetName ?? "custom settings")" : name(for: order)
    }

    /// Where a photo is, as seen from the open folder, or nil if it is directly in
    /// it. Without this, photos from different folders would look alike.
    static func subfolder(of item: MediaItem, in folder: Folder) -> String? {
        // Swift counts a "/" and an accent after it as one character, so a name that
        // starts with an accent would hide the "/". Scalars keep them apart.
        let path = item.path.displayPath.unicodeScalars.split(separator: "/")
        let depth = folder.path.displayPath.unicodeScalars.split(separator: "/").count
        let folders = path.dropLast().dropFirst(depth)
        return folders.isEmpty ? nil : folders.map { String($0) }.joined(separator: "/")
    }
}
