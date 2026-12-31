import Foundation
import Observation

/// A section at one of the sides that the user can close. The names are those of the saved settings.
enum SideSection: String, CaseIterable {
    case collections = "expandsCollections"
    case keywording = "expandsKeywording"
    case recentKeywords = "expandsRecentKeywords"
    case keywordList = "expandsKeywordList"
}

/// What chidori remembers about the sides of the window: how wide they are, which of their sections are open,
/// and where the lines between these are.
@MainActor
@Observable
final class SideSections {
    /// How the folders and the smart collections share the sidebar.
    let sidebar: SectionDivision
    /// How the sections about the photos share the right panel with the Keyword List.
    let rightPanel: SectionDivision
    /// How wide the user wants the sidebar and the right panel.
    let widths: SideWidths
    private var closed: Set<SideSection>
    @ObservationIgnored private let defaults: UserDefaults?

    /// - Parameter defaults: Where it is remembered, or nil to keep it in memory.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        sidebar = SectionDivision([.folders, .collections], defaults: defaults)
        rightPanel = SectionDivision([.keywording, .keywordList], defaults: defaults)
        widths = SideWidths(defaults: defaults)
        // Not `bool(forKey:)`, which is false for a setting that was never saved.
        closed = Set(SideSection.allCases.filter { defaults?.object(forKey: $0.rawValue) as? Bool == false })
    }

    func isOpen(_ section: SideSection) -> Bool { !closed.contains(section) }

    fileprivate func setOpen(_ isOpen: Bool, _ section: SideSection) {
        defaults?.set(isOpen, forKey: section.rawValue)
        // Setting it draws all sections again, also to the same value.
        if isOpen != self.isOpen(section) { closed.formSymmetricDifference([section]) }
    }
}

extension AppModel {
    var expandsCollections: Bool {
        get { sections.isOpen(.collections) }
        set { sections.setOpen(newValue, .collections) }
    }

    /// A message about a keyword stays when this section is closed. Without it, the photos below it would
    /// move.
    var expandsKeywording: Bool {
        get { sections.isOpen(.keywording) }
        set { sections.setOpen(newValue, .keywording) }
    }

    var expandsRecentKeywords: Bool {
        get { sections.isOpen(.recentKeywords) }
        set { sections.setOpen(newValue, .recentKeywords) }
    }

    var expandsKeywordList: Bool {
        get { sections.isOpen(.keywordList) }
        set {
            sections.setOpen(newValue, .keywordList)
            // The field above the list goes away without a word, and with it the keys.
            if !newValue { keywordList.highlighted = nil }
            keywordListMayHaveOpenedOrClosed()
        }
    }
}
