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

    static func labelText(for label: ChidoriDomain.Label?) -> String {
        guard let label else {
            return "No label"
        }
        return "\(name(for: label)) label"
    }

    static func folderDetail(
        indexState: IndexState,
        label: ChidoriDomain.Label?
    ) -> String {
        let state = LibrarySummaryText.folderStateText(indexState)
        guard let label else {
            return state
        }
        return "\(state) · \(labelText(for: label))"
    }

    /// Caption line for a grid or filmstrip cell: existing state/kind detail
    /// plus the label name when present.
    static func caption(detail: String, label: ChidoriDomain.Label?) -> String {
        guard let label else {
            return detail
        }
        let named = labelText(for: label)
        return detail.isEmpty ? named : "\(detail) · \(named)"
    }

    static func accessibilityLabel(
        parts: [String],
        label: ChidoriDomain.Label?
    ) -> String {
        var all = parts
        if let label {
            all.append(labelText(for: label))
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

    /// AppKit color used for the supplementary swatch in recycled grid cells.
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

/// Accessible menu for setting or clearing a color label.
struct ColorLabelMenu: View {
    let label: ChidoriDomain.Label?
    let isDisabled: Bool
    let accessibilityName: String
    let onSelect: (ChidoriDomain.Label?) -> Void

    var body: some View {
        Menu {
            Button("No label") {
                onSelect(nil)
            }
            Divider()
            ForEach(ChidoriDomain.Label.allCases, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    HStack {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(option.displayColor)
                        Text(ColorLabelText.labelText(for: option))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let label {
                    Circle()
                        .fill(label.displayColor)
                        .frame(width: 10, height: 10)
                }
                Text(ColorLabelText.labelText(for: label))
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(ColorLabelText.labelText(for: label))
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
