import SwiftUI
import ChidoriDomain

/// The numbers of the keywords used last, as the user saw them when adding one to these
/// photos.
struct HeldRecentKeywords {
    let itemIDs: Set<Int64>
    let keywordIDs: [Int64]
}

extension AppModel {
    /// There are as many keys.
    static let shownRecentKeywordLimit = 9
    static let recentKeywordLimit = 100

    /// The keywords used last, the newest first. The keys ⌥1 to ⌥9 add them.
    var recentKeywords: [KeywordOption] {
        guard let keywordTree else {
            return []
        }
        return (heldRecentKeywords?.keywordIDs ?? recentKeywordIDs)
            .filter { keywordTree.keyword(id: $0) != nil }
            .prefix(Self.shownRecentKeywordLimit)
            .map { KeywordOption(.existing($0), in: keywordTree) }
    }

    func addRecentKeyword(_ option: KeywordOption) {
        changeSelectedKeyword(.add([option.choice]))
    }

    /// Notes that these keywords were added. The last one is the newest.
    func noteUse(of choices: [KeywordChoice]) {
        var ids: [Int64] = []
        for id in choices.reversed().compactMap({ keywordTree?.id(of: $0) }) + recentKeywordIDs
        where !ids.contains(id) {
            ids.append(id)
        }
        if heldRecentKeywords == nil {
            heldRecentKeywords = HeldRecentKeywords(itemIDs: itemsForKeywords, keywordIDs: recentKeywordIDs)
        }
        recentKeywordIDs = Array(ids.prefix(Self.recentKeywordLimit))
    }

    /// Shows the newest order once the panel is about other photos. The selection also
    /// "changes" when a refresh finds nothing new.
    func updateShownRecentKeywords() {
        if let held = heldRecentKeywords, held.itemIDs != itemsForKeywords {
            heldRecentKeywords = nil
        }
    }

    /// Reads all keywords for the menu, which needs their names even without the panel.
    func readKeywordTree() async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        let tree = try? await Task.detached(priority: .userInitiated) { try keywords.all() }.value
        // A newer read may be under way.
        if let tree, !Task.isCancelled, tree != keywordTree {
            keywordTree = tree
        }
    }
}

/// The keywords used last, each with its key.
struct RecentKeywordRows: View {
    let model: AppModel

    var body: some View {
        let recent = model.recentKeywords
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Recent Keywords")
                    .font(.callout)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 3)
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, option in
                    Button {
                        model.addRecentKeyword(option)
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            KeywordPathView(names: option.names)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("⌥\(index + 1)")
                                .monospacedDigit()
                        }
                        .keywordRow(isHighlighted: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canChangePhotos)
                    .accessibilityLabel("Add \(option.path)")
                    .help("Add \(option.path) (Option-\(index + 1))")
                }
            }
        }
    }
}

/// The same in the menu bar.
struct RecentKeywordMenuItems: View {
    let model: AppModel

    var body: some View {
        let recent = model.recentKeywords
        if !recent.isEmpty {
            // Not in a submenu, where the keys would be harder to find.
            Section("Recent Keywords") {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, option in
                    Button(option.path) {
                        SelectionMenuItems.unlessTyping(in: model.panels?.window, isCharacter: true) {
                            model.addRecentKeyword(option)
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .option)
                }
            }
        }
    }
}

/// No keyword can be chosen for a key yet.
extension AppModel {
    var chosenKeyword: KeywordOption? { nil }

    func startChoosingKeyword() {}
    func toggleChosenKeyword() {}
}

extension KeywordEntry {
    var isChoosing: Bool { false }
}
