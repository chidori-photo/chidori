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

    /// The numbers stay as they are, so that the same key means the same keyword from photo to
    /// photo.
    func addRecentKeyword(_ option: KeywordOption, to photos: PhotosMeant) {
        changeKeyword(.add([option.choice]), of: photos, keepsNumbers: true)
    }

    /// Notes that the user typed or ticked these keywords. The last one is the newest.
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

    /// Reads all keywords for the panel, the menus and the filter.
    ///
    /// - Parameter force: Read again even after this revision was read. Change paths and the
    ///   window pass false, so each revision is read once. Retrying after a failure passes true.
    func readKeywordTree(force: Bool = true) async {
        guard let keywords = environment?.photoKeywords else {
            return
        }
        let revision = keywordRevision
        if let running = keywordTreeReads.task, keywordTreeReads.readRevision == revision {
            await running.value
            return
        }
        if !force, keywordTreeReads.readRevision == revision {
            return
        }
        keywordTreeReads.readRevision = revision
        let task = Task { @MainActor in
            let tree = try? await Task.detached(priority: .userInitiated) { try keywords.all() }.value
            // A read for a newer revision has put its own task there.
            if keywordTreeReads.readRevision == revision {
                keywordTreeReads.task = nil
            }
            // What was read before a change says nothing about the keywords now, nor does its failure.
            guard revision == keywordRevision else {
                return
            }
            if let tree {
                keepKeywordTree(tree, from: revision)
            } else {
                keywordList.couldNotRead = true
            }
        }
        keywordTreeReads.task = task
        await task.value
    }
}

/// The section with the keywords that the user typed or ticked last, each with its key.
struct RecentKeywordRows: View {
    let model: AppModel

    var body: some View {
        let recent = model.recentKeywords
        if !recent.isEmpty {
            ForEach(Array(recent.enumerated()), id: \.element.id) { index, option in
                if case .existing(let id) = option.choice {
                    RecentKeywordRow(model: model, option: option, id: id, number: index + 1)
                }
            }
        } else if model.keywordTree != nil {
            Text(KeywordText.noRecentKeywords)
                .font(.role(.explanation))
        }
    }
}

/// A keyword used last, with a check mark if all of the photos have it already.
private struct RecentKeywordRow: View {
    let model: AppModel
    let option: KeywordOption
    let id: Int64
    let number: Int

    var body: some View {
        // As in the Keyword List, nil until it is known what the photos have.
        let marks = model.keywordList.marks
        let isOnAll = marks?.mark(of: id) == .onAll
        let help = isOnAll
            ? KeywordText.alreadyThere([option.path], on: marks?.photoCount ?? 0) : "Add \(option.path)"
        PhotoButton(model: model) {
            model.addRecentKeyword(option, to: $0)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                KeywordPlaceText(option.path)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // It keeps its room, so that no name gets another line for other photos. Without
                // the box of the Keyword List, because a click here never takes a keyword away.
                Image(systemName: "checkmark")
                    .font(.role(.smallest))
                    .padding(.trailing, 2)
                    .opacity(isOnAll ? 1 : 0)
                Text("⌥\(number)")
                    .monospacedDigit()
            }
            // As high as the list's rows, so that no click falls between two of them.
            .keywordRow(isHighlighted: false, verticalPadding: 4)
        }
        .buttonStyle(.plain)
        .disabled(!model.enablesAddingKeywords)
        .accessibilityLabel("Add \(option.path)")
        .accessibilityValue(isOnAll ? marks?.text(of: id) ?? "" : "")
        .help(model.cannotGetKeywords ? KeywordText.cantGetKeywords : "\(help) (Option-\(number))")
        .keywordListRow(model: model, keywordID: id)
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
                            model.addRecentKeyword(option, to: model.photosOfMenuItem)
                        }
                    }
                    .keyboardShortcut(model.keyInWindow(KeyEquivalent(Character("\(index + 1)")), .option))
                }
            }
        }
    }
}
