import AppKit
import Observation

/// A rule or a group while the user drags it to another place in the editor's list. Only a stub
/// so far.
@MainActor
@Observable
final class RuleDrag {
    struct Target: Equatable {
        enum Mark: Equatable {
            /// A line below this row, as far in as rules at this depth.
            case line(below: Int, depth: Int)
            /// The row of a closed group.
            case group(Int)
        }

        let place: RuleDraft.Place
        let mark: Mark
    }

    /// The row that is dragged, or nil.
    private(set) var row: Int?
    /// Where it would go now. Nil if it can't, or would stay where it is.
    private(set) var target: Target?

    /// Where the rows are in `area`.
    @ObservationIgnored var frames: [Int: CGRect] = [:]
    /// The view behind all rows, which scrolls with them.
    @ObservationIgnored weak var area: NSView?

    func begin(_ row: Int) {}

    func move(from start: CGPoint, to point: CGPoint, level: CGFloat, in draft: RuleDraft, closed: Set<Int>) {}

    @discardableResult
    func end() -> RuleDraft.Place? { nil }

    static func target(
        of id: Int, at y: CGFloat, levels: Int, in draft: RuleDraft, lines: [RuleDraft.Line], frames: [Int: CGRect]
    ) -> Target? { nil }
}
