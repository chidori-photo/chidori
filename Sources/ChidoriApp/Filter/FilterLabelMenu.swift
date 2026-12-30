import AppKit
import SwiftUI
import ChidoriDomain

/// The color labels that the filter can ask for, in the bar and in the View menu. A photo needs
/// only one of those that are chosen.
struct FilterLabelItems: View {
    let model: AppModel

    var body: some View {
        ColorLabelMenuItems(
            text: model.labelText, isChecked: model.filtering.chosen.labels.contains,
            onSelect: model.toggleFilterLabel)
    }
}

/// The same as a button in the filter bar, which shows what is chosen. Whatever that is, it keeps
/// its width, so that what follows stays in place. macOS closes it after each choice:
/// `menuActionDismissBehavior(.disabled)`, which would keep it open, is only for iOS and tvOS.
struct FilterLabelMenu: View {
    let model: AppModel
    /// Whether there is only room for the dots of several labels, and for a short name.
    let isShort: Bool

    /// Enough for all six choices at once and for the names of the colors, which
    /// `everyChoiceOfLabelsFitsIntoTheBar` checks. A longer name of the user's own gets more room,
    /// up to a limit.
    var width: CGFloat {
        if isShort { return 96 }
        let font = NSFont.role(.explanation)
        let longest = ChidoriDomain.Label.allCases.map {
            (model.labelText.name(for: $0) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        // 40 for the dot, the arrow and the space around them.
        return min(max(longest.rounded(.up) + 40, 142), 170)
    }

    var body: some View {
        menu
            .frame(width: width, height: 22)
            .chosenFrame(!model.filtering.chosen.labels.isEmpty)
    }

    /// As wide as what is chosen.
    var menu: some View {
        let chosen = ColorLabelText.choices.filter(model.filtering.chosen.labels.contains)
        let names = chosen.map(model.labelText.labelText).joined(separator: " or ")
        return Menu {
            FilterLabelItems(model: model)
            Divider()
            Toggle(FilterText.anyLabel, isOn: Binding(
                get: { model.filtering.chosen.labels.isEmpty },
                set: { _ in model.clearFilterLabels() }
            ))
        } label: {
            HStack(spacing: 4) {
                if !chosen.isEmpty {
                    Image(nsImage: marks(of: chosen))
                }
                if chosen.count < 2 {
                    Text(chosen.first.map(model.labelText.shortText) ?? FilterText.anyLabel)
                        .lineLimit(1)
                } else if !isShort {
                    Text("\(chosen.count) labels")
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        // Borderless titles are gray.
        .foregroundStyle(.primary)
        .padding(.horizontal, 5)
        // It has the whole names, also of those that are cut off or only a dot.
        .help(chosen.isEmpty ? "Show photos by their color label" : names)
        .accessibilityLabel(FilterText.labelsName)
        .accessibilityValue(chosen.isEmpty ? FilterText.anyLabel : names)
    }

    /// The dots of these labels side by side, and a symbol for "no label". One picture, because a
    /// menu shows only the first one in its title. macOS runs the closure again for light and dark
    /// appearance.
    private func marks(of labels: [ChidoriDomain.Label?]) -> NSImage {
        let widths = labels.map { $0 == nil ? 11.0 : 9 }
        let space = 2.0
        let size = NSSize(width: widths.reduce(0, +) + space * Double(widths.count - 1), height: 12)
        let image = NSImage(size: size, flipped: false) { _ in
            var x = 0.0
            for (label, width) in zip(labels, widths) {
                let place = NSRect(x: x, y: (size.height - width) / 2, width: width, height: width)
                if let label {
                    label.nsColor.setFill()
                    NSBezierPath(ovalIn: place).fill()
                } else {
                    NSImage(systemSymbolName: "circle.slash", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(paletteColors: [.labelColor]))?.draw(in: place)
                }
                x += width + space
            }
            return true
        }
        // AppKit takes this for the name of the whole menu.
        image.accessibilityDescription = FilterText.labelsName
        return image
    }
}

#if DEBUG
#Preview("Labels in the filter") {
    let choices: [Set<ChidoriDomain.Label?>] = [
        [], [nil], [.red], [.blue], [nil, .red], [.red, .green, .purple], Set(ColorLabelText.choices),
    ]
    VStack {
        ForEach(choices, id: \.self) { labels in
            let model = PreviewFixtures.makeModel()
            let _ = model.filtering.chosen.labels = labels
            HStack {
                FilterLabelMenu(model: model, isShort: false)
                FilterLabelMenu(model: model, isShort: true)
            }
        }
    }
    .controlSize(.small)
    .font(.role(.explanation))
    .padding(24)
}
#endif
