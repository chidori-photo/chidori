import ChidoriDomain

/// How the folder tree and the folder's header show a `FolderMark`.
extension FolderMark {
    /// The words for the tooltip, VoiceOver and the folder's header.
    var text: String { "" }

    var outlineMark: OutlineMark {
        OutlineMark(shape: .symbol(""), text: text)
    }
}
