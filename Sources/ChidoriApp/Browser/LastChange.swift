import Observation
import ChidoriDomain

/// What Edit > Repeat can do again. Nothing remembers it yet.
enum RepeatableChange {
    case rating(Rating)
}

/// Keywords that the user added to photos at once, as he asked for them.
@MainActor
@Observable
final class KeywordsToRepeat {
    func set(_ choices: [KeywordChoice], in tree: KeywordTree?) {}

    func end() {}
}

/// What the user gave to photos last. It doesn't remember anything yet.
@MainActor
@Observable
final class LastChange {
    var change: RepeatableChange? { nil }

    func note(_ label: Label?) {}
    func note(_ rating: Rating) {}
    func startAdding() -> KeywordsToRepeat { KeywordsToRepeat() }

    func name(in tree: KeywordTree?, labels: ColorLabelText) -> String? { nil }
}
