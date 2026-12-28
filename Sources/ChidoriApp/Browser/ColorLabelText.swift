import AppKit
import SwiftUI
import ChidoriDomain

/// What the window and VoiceOver call the five color labels, with the names that the user gave them.
///
/// The only place that decides that. It has no default for the names, so nothing can leave them out
/// by mistake: whoever says a label's name needs one of these, and `AppModel.labelText` is the one
/// with the user's names.
///
/// Labels are shown by name as well as color, but for the folder tree, where the name is in the
/// tooltip. No two are called the same (`LabelNames`), so the short name is enough beside a dot. The
/// whole text says the color as well, for whoever knows a label by that or can't see the dot.
struct ColorLabelText: Equatable, Sendable {
    let names: LabelNames

    /// Without the user's names, for the few places that need the colors themselves.
    static let colors = ColorLabelText(names: LabelNames())

    static func color(of label: ChidoriDomain.Label) -> String {
        switch label {
        case .red: return "Red"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .purple: return "Purple"
        }
    }

    /// The user's own name, or else the color.
    func name(for label: ChidoriDomain.Label) -> String {
        names[label]?.text ?? Self.color(of: label)
    }

    /// The name inside a sentence or title: quoted if it is the user's own.
    func quoted(_ label: ChidoriDomain.Label) -> String {
        names[label].map { "“\($0.text)”" } ?? Self.color(of: label)
    }

    /// Everything a label menu offers, starting with no label.
    static let choices: [ChidoriDomain.Label?] = [nil] + ChidoriDomain.Label.allCases

    /// The title of the menu that labels photos. A single one goes without saying.
    static func menuTitle(for photoCount: Int) -> String {
        photoCount > 1 ? "Color Label for \(photoCount.formatted()) Photos" : "Color Label"
    }

    /// The whole text, such as "Blue label" or "To print (blue label)".
    func labelText(for label: ChidoriDomain.Label?) -> String {
        guard let label else {
            return "No label"
        }
        let color = "\(Self.color(of: label)) label"
        return names[label].map { "\($0.text) (\(color.lowercased()))" } ?? color
    }

    /// The same after the first words of a sentence. A name of the user's own stays as it is.
    func labelTextInSentence(for label: ChidoriDomain.Label?) -> String {
        let text = labelText(for: label)
        return label.flatMap { names[$0] } == nil ? text.lowercased() : text
    }

    /// The whole text for a tooltip where only the name is shown, and that may be cut off. Nil
    /// for a color, which has room everywhere but below small photos (`ThumbnailCollectionItem`).
    func tooltip(for label: ChidoriDomain.Label?) -> String? {
        label.flatMap { names[$0] } == nil ? nil : labelText(for: label)
    }

    /// Without the word "label" after a color. "None" alone wouldn't say of what.
    func shortText(for label: ChidoriDomain.Label?) -> String {
        label.map(name) ?? labelText(for: nil)
    }

    /// What a rule of a smart collection says. The color alone goes without "label" there.
    func ruleText(for label: ChidoriDomain.Label?) -> String {
        tooltip(for: label) ?? shortText(for: label)
    }

    /// What the menu in the toolbar shows. After a name of the user's own, "label" says nothing.
    ///
    /// - Parameter isShort: Whether there is only room for the color.
    func menuText(for label: ChidoriDomain.Label?, isShort: Bool) -> String {
        isShort || label.flatMap { names[$0] } != nil ? shortText(for: label) : labelText(for: label)
    }

    /// What VoiceOver says once a label was set or removed.
    func changed(_ label: ChidoriDomain.Label?, _ target: String) -> String {
        label.map { "\(labelText(for: $0)) set for \(target)" } ?? "Label removed from \(target)"
    }

    /// The label near the end of a folder's row, before its number: a dot, and the name for the
    /// tooltip. The names of folders need the room.
    func outlineDetail(for label: ChidoriDomain.Label) -> OutlineDetail {
        OutlineDetail(text: labelText(for: label), dotColor: label.nsColor)
    }

    /// What replaces the labels in the folder tree, which is made without the user's names
    /// (`OutlineTreeController.setReplacedDetails`).
    var replacedOutlineDetails: [OutlineDetail: OutlineDetail] {
        Dictionary(uniqueKeysWithValues: ChidoriDomain.Label.allCases.filter { names[$0] != nil }.map {
            (Self.colors.outlineDetail(for: $0), outlineDetail(for: $0))
        })
    }

    func accessibilityLabel(
        parts: [String],
        label: ChidoriDomain.Label?,
        hasKeywords: Bool = false
    ) -> String {
        var all = parts
        if let label {
            all.append(labelText(for: label))
        }
        if hasKeywords {
            all.append(KeywordText.hasKeywords)
        }
        return all.joined(separator: ", ")
    }
}

extension ChidoriDomain.Label {
    /// SwiftUI swatch used in the color-label menu.
    var displayColor: Color {
        switch self {
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }

    /// AppKit color of the label's dot.
    var nsColor: NSColor {
        switch self {
        case .red: return .systemRed
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        }
    }
}

extension ChidoriDomain.Label {
    /// A dot in the label's color. Menus draw a plain symbol in their text color and
    /// leave shapes out, but they keep the colors of an image like this. Since macOS 27
    /// they hide it too, unless the item asks for it, as those with a label do.
    ///
    /// - Parameter name: What VoiceOver reads instead of "Circle".
    func swatch(called name: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(paletteColors: [nsColor])
            .applying(NSImage.SymbolConfiguration(scale: .small))
        let image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: name)?
            .withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = false
        return image
    }
}

/// The choices of a color label menu, with a check mark at the current one.
struct ColorLabelMenuItems: View {
    let text: ColorLabelText
    let isChecked: (ChidoriDomain.Label?) -> Bool
    /// Only the Photo menu shows keys (`PhotoLabelMenu`).
    var key: (ChidoriDomain.Label?) -> KeyboardShortcut? = { _ in nil }
    let onSelect: (ChidoriDomain.Label?) -> Void

    var body: some View {
        ForEach(ColorLabelText.choices, id: \.self) { choice in
            // In a menu, a `Toggle` is an item with a check mark.
            Toggle(isOn: Binding(get: { isChecked(choice) }, set: { _ in onSelect(choice) })) {
                ColorLabelMenuItemLabel(label: choice, name: text.labelText(for: choice))
            }
            .keyboardShortcut(key(choice))
        }
    }
}

/// The name of a menu item for a color label, after a dot in its color.
struct ColorLabelMenuItemLabel: View {
    let label: ChidoriDomain.Label?
    let name: String

    var body: some View {
        if let label {
            // With this style, the item asks macOS to show its image.
            SwiftUI.Label { Text(name) } icon: { Image(nsImage: label.swatch(called: name)) }
                .labelStyle(.titleAndIcon)
        } else {
            Text(name)
        }
    }
}

/// Accessible menu for setting or clearing a color label.
struct ColorLabelMenu: View {
    let text: ColorLabelText
    let label: ChidoriDomain.Label?
    let isDisabled: Bool
    let accessibilityName: String
    /// Whether the title has only the name of the color, such as "Red".
    var isShort = false
    let onSelect: (ChidoriDomain.Label?) -> Void

    var body: some View {
        Menu {
            ColorLabelMenuItems(text: text, isChecked: { $0 == label }, onSelect: onSelect)
        } label: {
            HStack(spacing: 6) {
                if let label {
                    // AppKit takes the description of an image in a menu's title for the name of the
                    // whole menu, so this one has that name. Without any, VoiceOver would say "Circle".
                    Image(nsImage: label.swatch(called: accessibilityName))
                }
                Text(text.menuText(for: label, isShort: isShort))
                    .lineLimit(1)
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(text.labelText(for: label))
    }
}

#if DEBUG
#Preview("Color label menu") {
    VStack(alignment: .leading, spacing: 12) {
        ForEach(ChidoriDomain.Label.allCases, id: \.self) { label in
            ColorLabelMenu(
                text: .colors,
                label: label,
                isDisabled: false,
                accessibilityName: "Folder color label",
                onSelect: { _ in }
            )
        }
        ColorLabelMenu(
            text: PreviewFixtures.ownLabelText,
            label: nil,
            isDisabled: false,
            accessibilityName: "Folder color label",
            onSelect: { _ in }
        )
        ColorLabelMenu(
            text: PreviewFixtures.ownLabelText,
            label: .green,
            isDisabled: true,
            accessibilityName: "Folder color label",
            onSelect: { _ in }
        )
    }
    .padding(24)
}
#endif
