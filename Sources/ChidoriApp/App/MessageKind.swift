import SwiftUI

/// What kind of message the window shows, in the order in which it lists them. Whoever adds
/// a message has to choose one, because none is the default.
enum MessageKind: Int, CaseIterable {
    /// Labels could be lost.
    case danger
    /// The volume isn't there.
    case volumeAway
    /// Something didn't work, or only partly.
    case problem
    /// It goes on by itself.
    case waiting
    /// Nothing is wrong, also when nothing changed.
    case note
    /// Something that the user asked for is finished.
    case done

    var symbol: String {
        switch self {
        case .danger: "exclamationmark.octagon"
        case .volumeAway: "externaldrive.badge.xmark"
        case .problem: "exclamationmark.triangle"
        case .waiting: "clock"
        case .note: "info.circle"
        case .done: "checkmark.circle"
        }
    }

    /// What VoiceOver says for a message, because it doesn't read the symbol. A danger, a
    /// problem and a note always begin with their kind. The words of the text never decide
    /// that, because a quoted name can have any words in it. The other texts say themselves
    /// that the volume is away, that something is going on, or what is done.
    func spoken(_ text: String) -> String {
        switch self {
        case .danger: "Urgent: \(text)"
        case .problem: "Problem: \(text)"
        case .note: "Note: \(text)"
        case .volumeAway, .waiting, .done: text
        }
    }
}

extension ContainerValues {
    /// A message tells it to the list that it is in. Views can only pass a value up to the
    /// one around them with a type like this one, which SwiftUI fills in for `@Entry`.
    @Entry var messageKind: MessageKind?
}
