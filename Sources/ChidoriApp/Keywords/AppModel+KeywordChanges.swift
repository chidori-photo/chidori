import ChidoriDomain
import ChidoriServices

/// Why keywords couldn't be changed.
enum KeywordActionError: Error, Equatable, Sendable {
    case itemMoved
    case itemsMoved
    case tooManyItems(Int)

    var userMessage: String { "" }
}

struct KeywordAnnouncement: Equatable {
    let number: Int
    let text: String
}

struct KeywordsToConfirm {
    let title: String
}

struct KeywordOption: Identifiable, Equatable, Sendable {
    let choice: KeywordChoice
    let names: [String]

    var id: KeywordChoice { choice }
    var path: String { names.joined(separator: " > ") }
    var isNew: Bool { false }
}

struct KeywordSuggestions: Equatable, Sendable {
    let options: [KeywordOption]
    let hiddenCount: Int
    let new: [KeywordOption]
}

struct KeywordQuestions: Sendable {
    struct Question: Identifiable, Sendable {
        let id: Int
        let typed: String
        let options: [KeywordOption]
    }

    let questions: [Question]
    var current: Question? { questions.first }
}

/// What the user typed into the field for adding keywords.
struct KeywordEntry: Sendable {
    var text = ""
    var highlighted: Int?
    var problem: String?

    mutating func remove(_ added: String) {}
}

struct PhotosToKeyword: Sendable {
    func items() async -> [MediaItem]? { nil }
}

/// Adding keywords doesn't do anything yet.
extension AppModel {
    var keywordSuggestions: KeywordSuggestions? { nil }
    var keywordQuestions: KeywordQuestions? { nil }
    var photosToKeyword: PhotosToKeyword { PhotosToKeyword() }

    func typeKeywords(_ text: String) {}
    func moveInKeywordOptions(forward: Bool) -> Bool { false }
    func takeKeywordText() {}
    func pickKeyword(_ option: KeywordOption, for questionID: Int) {}
    func addKeywordText(taking option: KeywordOption? = nil) {}
    func confirmKeywords(_ confirmed: KeywordsToConfirm) {}
    func goToKeywordField() {}
}
