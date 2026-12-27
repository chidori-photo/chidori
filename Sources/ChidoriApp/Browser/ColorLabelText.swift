import AppKit
import SwiftUI
import ChidoriDomain

/// Presentation text and colors for the five shared color labels.
///
/// Labels are always shown by name as well as color (domain invariant D8):
/// the menu title, folder details, grid captions and accessibility labels all
/// include the label name.
enum ColorLabelText {
    static func name(for label: ChidoriDomain.Label) -> String {
        switch label {
        case .red: return "Red"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .purple: return "Purple"
        }
    }

    /// Everything a label menu offers, starting with no label.
    static let choices: [ChidoriDomain.Label?] = [nil] + ChidoriDomain.Label.allCases

    /// The title of the menu that labels photos. A single one goes without saying.
    static func menuTitle(for photoCount: Int) -> String {
        photoCount > 1 ? "Color Label for \(photoCount.formatted()) Photos" : "Color Label"
    }

    static func labelText(for label: ChidoriDomain.Label?) -> String {
        guard let label else {
            return "No label"
        }
        return "\(name(for: label)) label"
    }

    /// Without the word "label" after a color. "None" alone wouldn't say of what.
    static func shortText(for label: ChidoriDomain.Label?) -> String {
        label.map(name) ?? labelText(for: nil)
    }

    /// What VoiceOver says once a label was set or removed.
    static func changed(_ label: ChidoriDomain.Label?, _ target: String) -> String {
        label.map { "\(labelText(for: $0)) set for \(target)" } ?? "Label removed from \(target)"
    }

    /// The label at the end of a folder's row: a dot and the name.
    static func outlineDetail(for label: ChidoriDomain.Label) -> OutlineDetail {
        OutlineDetail(text: name(for: label), spokenText: labelText(for: label), dotColor: label.nsColor)
    }

    /// Caption line for a grid cell. The label drops the word "label" before a state or after
    /// a rating, so that a narrow cell shows its whole name.
    static func caption(detail: String, label: ChidoriDomain.Label?, isAlone: Bool = true) -> String {
        guard let label else {
            return detail
        }
        guard detail.isEmpty else {
            return "\(name(for: label)) · \(detail)"
        }
        return isAlone ? labelText(for: label) : name(for: label)
    }

    static func accessibilityLabel(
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
    /// VoiceOver reads it as the label and not as "Circle".
    var swatch: NSImage {
        let configuration = NSImage.SymbolConfiguration(paletteColors: [nsColor])
            .applying(NSImage.SymbolConfiguration(scale: .small))
        let name = ColorLabelText.labelText(for: self)
        let image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: name)?
            .withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = false
        return image
    }
}

/// The choices of a color label menu, with a check mark at the current one.
struct ColorLabelMenuItems: View {
    let isChecked: (ChidoriDomain.Label?) -> Bool
    /// Only the Photo menu shows keys (`PhotoLabelMenu`).
    var key: (ChidoriDomain.Label?) -> KeyboardShortcut? = { _ in nil }
    let onSelect: (ChidoriDomain.Label?) -> Void

    var body: some View {
        ForEach(ColorLabelText.choices, id: \.self) { choice in
            // In a menu, a `Toggle` is an item with a check mark.
            Toggle(isOn: Binding(get: { isChecked(choice) }, set: { _ in onSelect(choice) })) {
                ColorLabelMenuItemLabel(label: choice, name: ColorLabelText.labelText(for: choice))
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
            SwiftUI.Label { Text(name) } icon: { Image(nsImage: label.swatch) }
                .labelStyle(.titleAndIcon)
        } else {
            Text(name)
        }
    }
}

/// Accessible menu for setting or clearing a color label.
struct ColorLabelMenu: View {
    let label: ChidoriDomain.Label?
    let isDisabled: Bool
    let accessibilityName: String
    /// Whether the title has only the name of the color, such as "Red".
    var isShort = false
    let onSelect: (ChidoriDomain.Label?) -> Void

    var body: some View {
        Menu {
            ColorLabelMenuItems(isChecked: { $0 == label }, onSelect: onSelect)
        } label: {
            HStack(spacing: 6) {
                if let label {
                    Image(nsImage: swatch(of: label))
                }
                Text(isShort ? ColorLabelText.shortText(for: label) : ColorLabelText.labelText(for: label))
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(ColorLabelText.labelText(for: label))
    }

    /// AppKit takes the description of an image in a menu's title for the name of the
    /// whole menu, so this one has that name. Without any, VoiceOver would say "Circle".
    private func swatch(of label: ChidoriDomain.Label) -> NSImage {
        let image = label.swatch
        image.accessibilityDescription = accessibilityName
        return image
    }
}

#if DEBUG
#Preview("Color label menu") {
    VStack(alignment: .leading, spacing: 12) {
        ForEach(ChidoriDomain.Label.allCases, id: \.self) { label in
            ColorLabelMenu(
                label: label,
                isDisabled: false,
                accessibilityName: "Folder color label",
                onSelect: { _ in }
            )
        }
        ColorLabelMenu(
            label: nil,
            isDisabled: false,
            accessibilityName: "Folder color label",
            onSelect: { _ in }
        )
        ColorLabelMenu(
            label: .green,
            isDisabled: true,
            accessibilityName: "Folder color label",
            onSelect: { _ in }
        )
    }
    .padding(24)
}
#endif
