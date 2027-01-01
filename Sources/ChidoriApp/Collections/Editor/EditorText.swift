import Foundation
import ChidoriDomain

/// What the editor of smart collections says.
enum EditorText {
    static func title(isNew: Bool) -> String { isNew ? "New Smart Collection" : "Edit Smart Collection" }
    static let listName = "Rules"
    static let theseFit = "these fit"
    static let choose = "Choose…"
    static let nested = "Nested"
    static let nestedHelp = "Also finds photos with a keyword inside this one"
    static let datesLeaveOut = "Also finds photos without a capture date."
    static let starsLeaveOut = "Also finds rejected photos and those without a rating."
    static let countsAsOne = "Places > Rome counts as one keyword."
    /// VoiceOver would read the arrow as "greater than".
    static let countsAsOneSpoken = "Rome inside Places counts as one keyword."
    static let pathHint = "/Winter/ finds folders with exactly this name."
    static let replaces = "The rules from before can't be read. Saving replaces them with these."
    static let subfolders = "Subfolders"
    static let folderMissing = "This folder is missing. If it was renamed or moved, choose it again."
    static let foldersNotRead = "Folders that chidori hasn't read yet aren't here. Expand them in the sidebar first."
    static let noOtherCollections = "There are no others that it can use."
    static let discardQuestion = "Discard the changes?"
    static let discard = "Discard Changes"
    static let keepEditing = "Keep Editing"
    static let removeRule = "Remove Rule"
    static let removeGroup = "Remove Group"
    static let addRule = "Add Rule"
    static let addGroup = "Add Group"
    static let lastRule = "A smart collection needs a rule."
    static let waits = "Waiting for earlier changes to be saved. Cancel stops this."
    /// - Parameter why: From `AppModel.whyNotChanged(_:)`.
    static func couldNotSave(_ why: String) -> String { "Couldn't save the smart collection. \(why)" }
    static func notSaved(because reason: String) -> String { "The smart collection wasn't saved, because \(reason)." }
    static let full = "There can be at most \(RuleTree.maxRuleCount) rules, and groups in \(RuleTree.maxDepth) levels."

    static func name(_ kind: RuleDraft.GroupKind) -> String {
        switch kind {
        case .all: "All of"
        case .any: "Any of"
        case .none: "None of"
        case .notAll: "Not all of"
        }
    }

    static func name(_ kind: RuleKind) -> String {
        switch kind {
        case .label: "Color Label"
        case .rating: FilterText.ratingName
        case .keyword: "Keyword"
        case .numberOfKeywords: "Number of Keywords"
        case .date: "Capture Date"
        case .kind: "Kind"
        case .path: "Path"
        case .folder: "Folder"
        case .collection: "Collection"
        }
    }

    static func name(_ group: RuleKindGroup) -> String {
        switch group {
        case .marks: "Rating and Label"
        case .keywords: "Keywords"
        case .file: "File"
        case .source: "Source"
        }
    }

    static func name(_ kind: MediaKind) -> String {
        switch kind {
        case .photo: "Photo"
        case .video: "Video"
        case .unsupported: "Other file"
        }
    }

    /// What a rule can ask of a rating, in the order of the filter. Its "Not rejected" is the
    /// "is not" of the second menu here.
    static let ratings = FilterText.ratings.filter { $0 != .notRejected }

    /// What the second menu offers. Each entry changes the rule in its own way.
    static func relations(of rule: DraftRule) -> [(name: String, rule: DraftRule)] {
        func pair(_ plain: String, _ negated: String) -> [(name: String, rule: DraftRule)] {
            [(name: plain, rule: DraftRule(rule.value)), (name: negated, rule: DraftRule(rule.value, isNegated: true))]
        }
        switch rule.value {
        case .label, .rating, .kind: return pair("is", "is not")
        case .keyword, .noKeyword:
            // One menu for both, although they are stored as different rules.
            let one = if case .keyword = rule.value { rule.value } else { DraftRule.Value.keyword(nil, includesNested: true) }
            return [
                (name: "has", rule: DraftRule(one)), (name: "doesn't have", rule: DraftRule(one, isNegated: true)),
                (name: "has any", rule: DraftRule(.noKeyword, isNegated: true)), (name: "has none", rule: DraftRule(.noKeyword)),
            ]
        case .numberOfKeywords(let numbers):
            func relation(_ form: DraftNumbers.Form, isNegated: Bool) -> (name: String, rule: DraftRule) {
                (name: name(form, isNegated), rule: DraftRule(.numberOfKeywords(numbers.compared(form)), isNegated: isNegated))
            }
            var relations = DraftNumbers.Form.allCases.map { relation($0, isNegated: false) }
            relations.insert(relation(.exactly, isNegated: true), at: 1)
            // The editor makes no other "is not", because "is at least" says the same as "is not less
            // than". But a stored one has to say what it means.
            if rule.isNegated, numbers.form != .exactly { relations.append(relation(numbers.form, isNegated: true)) }
            return relations
        case .path: return pair("contains", "doesn't contain")
        case .folder, .collection: return pair("is in", "is not in")
        case .captured(let dates):
            return [false, true].flatMap { isNegated in
                DraftDates.Form.allCases.map { form in
                    var dates = dates
                    dates.form = form
                    return (name: relation(form, isNegated), rule: DraftRule(.captured(dates), isNegated: isNegated))
                }
            }
        case .fixed: return []
        }
    }

    private static func name(_ form: DraftNumbers.Form, _ isNegated: Bool) -> String {
        let name = switch form {
        case .exactly: ""
        case .lessThan: " less than"
        case .atMost: " at most"
        case .atLeast: " at least"
        case .moreThan: " more than"
        case .between: " between"
        }
        return (isNegated ? "is not" : "is") + name
    }

    private static func relation(_ form: DraftDates.Form, _ isNegated: Bool) -> String {
        let name = switch form {
        case .between: "between"
        case .from: "from"
        case .before: "before"
        }
        return (isNegated ? "is not " : "is ") + name
    }

    /// The entry of the second menu that is chosen.
    static func relation(of rule: DraftRule) -> String {
        relations(of: rule).first { $0.rule == rule }?.name ?? ""
    }

    /// Below the rule, if something about it surprises.
    static func hint(_ rule: DraftRule, in context: RuleContext) -> String? {
        switch rule.value {
        case .folder(let id?, _) where context.folder(id)?.isMissing == true: folderMissing
        case .captured where rule.isNegated: datesLeaveOut
        case .rating(.atLeast) where rule.isNegated: starsLeaveOut
        case .path: pathHint
        case .numberOfKeywords: countsAsOne
        default: nil
        }
    }

    static func problem(_ reason: RuleProblem.Reason) -> String {
        switch reason {
        case .noKeywordChosen: "Choose a keyword."
        case .keywordDeleted: "A keyword was deleted. Choose another."
        case .noSuchNumber: "Enter a whole number from 0 to \(NumberOfKeywords.largest.formatted())."
        case .daysReversed: "The last day is before the first one."
        case .noPathText: "Enter a text for the path."
        case .pathTextTooLong: "The text for the path is too long."
        case .pathTextHasHiddenCharacters: "The text for the path has a line break or an invisible character."
        case .noFolderChosen: "Choose a folder."
        case .folderDeleted: "A folder is no longer in the catalog. Choose another."
        case .noCollectionChosen: "Choose a smart collection."
        case .collectionDeleted: "A smart collection was deleted. Choose another."
        case .makesLoop: "This smart collection would use itself. Choose another for the rule."
        case .tooMany: full
        }
    }

    // MARK: - Moving

    static let handleHelp = "Drag to move, or click for a menu"
    static let tooDeep = "It can't go there, because groups can only be in \(RuleTree.maxDepth) levels."

    static func name(_ step: RuleDraft.MoveStep) -> String {
        switch step {
        case .up: "Move Up"
        case .down: "Move Down"
        case .outOfGroup: "Move Out of Group"
        case .intoGroupAbove: "Move into Group Above"
        }
    }

    /// - Parameter spoken: What VoiceOver reads for the row.
    static func handle(_ spoken: String) -> String { "Move, \(spoken)" }

    /// What VoiceOver says once a row has moved, such as "Moved. Rule 2 of 3 in Any of".
    static func moved(_ line: RuleDraft.Line) -> String { ["Moved", place(line)].compactMap(\.self).joined(separator: ". ") }

    /// Nil for the outermost group.
    private static func place(_ line: RuleDraft.Line) -> String? {
        line.parent.map { "Rule \(line.number) of \(line.siblingCount) in \(name($0.kind))" }
    }

    // MARK: - How many photos fit

    static let notCountedYet = "Not counted yet."

    static func matches(_ answer: MatchCounter.Answer?, isCounting: Bool, missesFolders: Bool) -> String {
        let counting = isCounting ? ["Counting…"] : []
        return switch answer {
        case .count(let count):
            ([fit(count)] + (missesFolders ? [CollectionText.missesFolders] : []) + counting).joined(separator: " · ")
        case .failed(let reason): ([reason] + counting).joined(separator: " ")
        case nil: counting.joined()
        }
    }

    /// Worded as for the number of a keyword in the details of the selected photos.
    static func fit(_ count: RuleMatchCount) -> String {
        guard count.total > 0 else { return "No photos or videos fit" }
        return KeywordText.photos(count.total, others: count.unsupportedCount) + (count.total == 1 ? " fits" : " fit")
    }

    static func notCounted(_ error: any Error, editing id: Int64?, in tree: CollectionTree?) -> String {
        if case CatalogError.smartCollectionLoop(let collections) = error { return loop(collections, in: tree) }
        guard let problem = CollectionProblem(error, of: id) else { return "Couldn't count the photos." }
        return "Couldn't count the photos, because \(problem.reason)."
    }

    // MARK: - A rule in words

    /// Capture dates are in local clock time without a zone, which is stored as if it were GMT.
    static func day(_ day: CaptureDay) -> String {
        var style = Date.FormatStyle(date: .numeric, time: .omitted)
        style.timeZone = .gmt
        return day.date.formatted(style)
    }

    /// The value as VoiceOver reads it, and as a rule that can't be changed is shown.
    static func value(of rule: DraftRule, in context: RuleContext, labels: ColorLabelText) -> String {
        switch rule.value {
        case .label(let label): return labels.ruleText(for: label)
        case .rating(let rating): return FilterText.rating(rating)
        case .keyword(nil, _): return "no keyword chosen"
        case .keyword(let id?, let includesNested):
            // A comma reads better than the arrow.
            let path = FilterText.keyword(id, in: context.keywords).replacing(" > ", with: ", ")
            return includesNested && context.hasKeyword(id) ? "\(path), with nested ones" : path
        case .noKeyword: return ""
        case .numberOfKeywords(let numbers):
            func number(_ typed: String) -> String { typed.isEmpty ? "no number" : typed }
            return numbers.form == .between ? "\(number(numbers.first)) and \(number(numbers.last))" : number(numbers.first)
        case .captured(let dates):
            return dates.form == .between ? "\(day(dates.first)) and \(day(dates.last))" : day(dates.first)
        case .kind(let kind): return name(kind)
        case .path(let text): return text.isEmpty ? "no text" : text
        case .folder(let id, let includesSubfolders):
            let name = folder(id, in: context)
            guard let folder = id.flatMap(context.folder) else { return name }
            return name + (includesSubfolders ? " and its subfolders" : "") + (folder.isMissing ? ", missing" : "")
        case .collection(let id): return collection(id, in: context)
        case .fixed(let fixed): return FixedRuleText.text(fixed, isNegated: rule.isNegated)
        }
    }

    /// The whole path, because folders in different places often have the same name.
    static func folder(_ id: Int64?, in context: RuleContext) -> String {
        guard let id else { return "no folder chosen" }
        return context.folder(id)?.path.displayPath ?? "Deleted folder"
    }

    /// With the collection folders that it is in, because a name is only unique in its folder.
    static func collection(_ id: Int64?, in context: RuleContext) -> String {
        guard let id else { return "no smart collection chosen" }
        guard let collection = context.collection(id) else {
            return context.isCollectionGone(id) ? "Deleted smart collection" : CollectionText.name(nil)
        }
        return CollectionText.path(of: collection, in: context.collections)
    }

    /// Why the catalog refused the rules: each one uses the next, and the last one the first.
    static func loop(_ collections: [CollectionReference], in tree: CollectionTree?) -> String {
        let names = collections.map { "“\(CollectionText.path(of: $0, in: tree))”" }
        guard let first = names.first else { return couldNotSave(CatalogText.tryAgain) }
        guard names.count > 1 else { return "\(first) would use itself." }
        return "\(first) would use itself: it uses "
            + (names.dropFirst() + [first]).joined(separator: ", which uses ") + "."
    }

    /// What VoiceOver says about a row, such as "Keyword has Places, Italy, with nested ones.
    /// Rule 1 of 3 in All of".
    static func spoken(
        _ line: RuleDraft.Line, isClosed: Bool, in context: RuleContext, labels: ColorLabelText
    ) -> String {
        let text = switch line.row.content {
        case .group(let kind, let rows):
            "\(name(kind)) \(theseFit), \(rows.count == 1 ? "1 rule" : "\(rows.count) rules")\(isClosed ? ", closed" : "")"
        case .rule(let rule):
            ([rule.kind.map(name) ?? "", relation(of: rule), value(of: rule, in: context, labels: labels)])
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        return [text, place(line)].compactMap(\.self).joined(separator: ". ")
    }
}

/// Rules that the editor shows as text, because it can't change them.
enum FixedRuleText {
    static func text(_ rule: CollectionRule, isNegated: Bool) -> String {
        switch rule {
        case .captured(let range):
            // Whole days are changed with the menus. A photo from the last moment isn't found, which
            // "until" says.
            let moments = switch (range.from, range.before) {
            case (let from?, let before?): "from \(moment(from)) until \(moment(before))"
            case (let from?, nil): "from \(moment(from))"
            case (nil, let before?): "before \(moment(before))"
            case (nil, nil): ""
            }
            return "Capture Date is \(isNegated ? "not " : "")\(moments)"
        // The editor can change these.
        case .all, .any, .not, .label, .rejected, .stars, .keyword, .noKeyword, .numberOfKeywords, .kind, .pathContains,
             .folder, .collection:
            return ""
        }
    }

    /// To the second, and to the millisecond if it isn't a full one.
    private static func moment(_ milliseconds: Int64) -> String {
        var style = Date.FormatStyle(date: .numeric, time: .standard)
        // As in `EditorText.day`.
        style.timeZone = .gmt
        if milliseconds % 1_000 != 0 { style = style.secondFraction(.fractional(3)) }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1_000).formatted(style)
    }
}

extension CaptureDay {
    var date: Date { Date(timeIntervalSince1970: Double(start) / 1_000) }

    /// The day that a calendar in GMT shows for this date.
    init(_ date: Date) { self.init(containing: Int64((date.timeIntervalSince1970 * 1_000).rounded(.down))) }
}
