import Foundation
import Observation
import ChidoriDomain

/// The user's names for the color labels, and what is being typed as a new one in Settings.
///
/// A class of its own keeps these properties together, because an extension of `AppModel` can't
/// store any. The typed text is here and not in the view, so that quitting can still save it.
@MainActor
@Observable
final class LabelNaming {
    /// Why a label didn't get the typed name.
    enum Refusal: Equatable {
        /// This other one is called that, or it is the word for its color.
        case taken(by: Label)
        /// The choice without a label is called that.
        case meansNone
        case tooLong
        /// The catalog couldn't be changed. The last sentences of the message say why.
        case failed(why: String)

        /// - Parameter why: From `AppModel.whyNotChanged(_:)`.
        init(_ error: any Error, why: String) {
            switch error {
            case CatalogError.labelNameTaken(let other): self = .taken(by: other)
            case CatalogError.labelNameMeansNone: self = .meansNone
            case CatalogError.labelNameTooLong: self = .tooLong
            default: self = .failed(why: why)
            }
        }
    }

    /// As they are in the catalog.
    private(set) var names = LabelNames()
    /// What the user typed and nobody has saved yet.
    fileprivate(set) var typed: [Label: String] = [:]
    /// The typed names that were refused. Typing something else begins anew.
    fileprivate(set) var refusals: [Label: Refusal] = [:]
    /// The names that are being saved, or wait for that. Return and leaving the field often come
    /// right after each other, and mean the same.
    @ObservationIgnored fileprivate var saving: [Label: String] = [:]

    /// Everything that says a label's name follows.
    func show(_ names: LabelNames) {
        self.names = names
    }

    /// What the field for a label shows.
    func fieldText(for label: Label) -> String {
        typed[label] ?? names[label]?.text ?? ""
    }

    func type(_ text: String, for label: Label) {
        // SwiftUI also writes the same text back, such as when the field gets the keyboard.
        guard text != fieldText(for: label) else {
            return
        }
        typed[label] = text
        refusals[label] = nil
    }

    /// Forgets a name that was refused, so the field shows the present one again.
    func forgetRefused(_ label: Label) {
        typed[label] = nil
        refusals[label] = nil
    }

    /// Why the typed name wasn't taken over, for Settings and the window. Nil if nothing is wrong.
    func problem(with label: Label) -> String? {
        let color = ColorLabelText.color(of: label).lowercased()
        let name = fieldText(for: label)
        return switch refusals[label] {
        case .taken(let other):
            "The \(color) label can't be called “\(name)”, because that is the \(ColorLabelText.color(of: other).lowercased()) label."
        case .meansNone:
            "The \(color) label can't be called “\(name)”, because that means having no label."
        case .tooLong:
            "The name for the \(color) label is too long. It can have at most \(LabelName.maxLength) characters."
        case .failed(let why):
            "Couldn't save the name “\(name)” for the \(color) label. \(why)"
        case nil: nil
        }
    }
}

extension AppModel {
    /// What everything calls the color labels, with the user's names.
    var labelText: ColorLabelText { ColorLabelText(names: labelNaming.names) }

    /// Before the window shows the first photo, so that no label changes its name there. If they
    /// can't be read, neither can the library, and the window says that.
    func readLabelNames(using environment: AppEnvironment) async {
        guard let service = environment.labelNames,
              let names = try? await Task.detached(priority: .userInitiated, operation: { try service.all() }).value else {
            return
        }
        labelNaming.show(names)
    }

    /// Saves what the user typed as the name of a label, once that is finished: with Return, or by
    /// leaving the field or the window. Then everything uses it.
    ///
    /// - Parameter isAgain: Whether to try a name again that was refused, as Return does.
    func saveLabelName(_ label: Label, isAgain: Bool = false) {
        guard let service = environment?.labelNames, let typed = labelNaming.typed[label],
              labelNaming.saving[label] != typed, isAgain || labelNaming.refusals[label] == nil else {
            return
        }
        labelNaming.saving[label] = typed
        // Quitting waits for it here.
        afterEarlierChanges(mayChangePhotos: false) { model in
            let naming = model.labelNaming
            defer {
                // Another name can wait by now.
                if naming.saving[label] == typed { naming.saving[label] = nil }
            }
            do {
                naming.show(try await Task.detached(priority: .userInitiated) {
                    try service.call(label, typed)
                }.value)
                if naming.typed[label] == typed {
                    naming.forgetRefused(label)
                }
            } catch {
                // Shows damage, which is news whatever is in the field by now.
                let why = await model.whyNotChanged(error)
                // The user can have typed something else meanwhile.
                guard naming.typed[label] == typed else {
                    return
                }
                naming.refusals[label] = LabelNaming.Refusal(error, why: why)
                model.quitting?.hasOtherFailure = true
                if let problem = naming.problem(with: label) {
                    model.sayProblem(problem, about: .labelNames)
                }
            }
        }
    }

    func saveTypedLabelNames() {
        for label in Label.allCases {
            saveLabelName(label)
        }
    }
}
