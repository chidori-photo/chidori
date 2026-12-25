/// What kind of message the window shows, in the order in which it lists them.
enum MessageKind: Int, CaseIterable {
    case danger, volumeAway, problem, waiting, note, done

    var symbol: String { "exclamationmark.triangle" }

    func spoken(_ text: String) -> String { text }
}
