import AppKit
import SwiftUI
import ChidoriDomain

/// A key that gives the selected photos a rating or a color label, or takes one away. With Shift,
/// the next photo follows.
struct AnnotationKey: Equatable {
    enum Choice: Hashable {
        case rating(Rating)
        /// Nil removes the label.
        case label(ChidoriDomain.Label?)
    }

    let choice: Choice
    let goesOn: Bool

    private static let choices = RatingText.choices.map(Choice.rating) + ColorLabelText.choices.map(Choice.label)

    /// Nil if the event is another key.
    @MainActor
    init?(_ event: NSEvent) {
        guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else {
            return nil
        }
        // With Shift, the key for 1 types an exclamation mark, and with Caps Lock, that for P a
        // capital letter. So the key itself counts too.
        let characters = [event.charactersIgnoringModifiers, event.characters(byApplyingModifiers: [])]
        guard let choice = Self.choices.first(where: { characters.contains(Self.character(for: $0)) }) else {
            return nil
        }
        self.choice = choice
        goesOn = event.modifierFlags.contains(.shift)
    }

    /// Ratings have the keys of Lightroom Classic, and so have the first four labels. P and U are
    /// chidori's own.
    private static func character(for choice: Choice) -> String {
        switch choice {
        case .rating(.unrated): "0"
        case .rating(.rejected): "x"
        case .rating(.stars(let stars)): "\(stars.rawValue)"
        case .label(.red): "6"
        case .label(.yellow): "7"
        case .label(.green): "8"
        case .label(.blue): "9"
        case .label(.purple): "p"
        case .label(nil): "u"
        }
    }

    /// The key of a menu item, or nil without the window (`AppModel.keyInWindow`).
    @MainActor
    static func shortcut(for choice: Choice, goesOn: Bool = false, in model: AppModel) -> KeyboardShortcut? {
        model.keyInWindow(KeyEquivalent(Character(character(for: choice))), goesOn ? .shift : [])
    }

    /// What a menu item calls the same as a key with Shift.
    static func nameWithNextPhoto(_ name: String) -> String { "\(name), then next photo" }

    /// Runs what a menu item with such a key does.
    ///
    /// - Parameter choose: For an item that was chosen in the open menu, whose title named the
    ///   photos.
    @MainActor
    static func perform(in model: AppModel, orChoose choose: () -> Void) {
        guard let event = NSApp.currentEvent, let key = AnnotationKey(event) else {
            choose()
            return
        }
        // The key counts and not the item, because macOS can take 1 for the item with Shift. And
        // nobody has read a title, so it is about what is selected now.
        SelectionMenuItems.ifForPhotos(event: event) { model.perform(key) }
    }
}

extension AppModel {
    /// What a key for ratings or labels does to the photos that are selected now.
    func perform(_ key: AnnotationKey) {
        // Holding it down with Shift would go through one photo after the other.
        guard !NSApplication.shared.isKeyHeldDown else {
            return
        }
        switch key.choice {
        case .rating(let rating):
            chooseRating(rating, for: photosNow, goesOn: key.goesOn)
        case .label(let label):
            // Starts now, so that the next key can't change the photo before.
            Task.immediate { await chooseLabel(label, for: photosNow, goesOn: key.goesOn) }
        }
    }
}
