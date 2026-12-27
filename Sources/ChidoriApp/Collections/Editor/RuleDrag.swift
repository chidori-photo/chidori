import AppKit
import Observation

/// A rule or a group while the user drags it to another place in the editor's list. Nothing moves
/// before the user lets go: a line shows where it would go.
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

    func begin(_ row: Int) {
        self.row = row
        target = nil
    }

    /// - Parameters:
    ///   - start: Where the user took hold of it, in the coordinates of `area`, as is `point`.
    ///   - level: How much further in each level is.
    func move(from start: CGPoint, to point: CGPoint, level: CGFloat, in draft: RuleDraft, closed: Set<Int>) {
        guard let row else { return }
        let new = Self.target(
            of: row, at: point.y, levels: Int(((point.x - start.x) / level).rounded()), in: draft,
            lines: draft.lines(closed: closed), frames: frames)
        // Equal ones would draw the rows again with each move of the pointer.
        if new != target { target = new }
    }

    /// The pointer is where nothing can go.
    func leave() {
        if target != nil { target = nil }
    }

    /// - Returns: Where it goes, or nil if it stays.
    @discardableResult
    func end() -> RuleDraft.Place? {
        defer {
            row = nil
            target = nil
        }
        return target?.place
    }

    /// Between two rows, a rule can go to the end of the inner group or behind it. As in the
    /// sidebar, how far the pointer has gone sideways decides that.
    ///
    /// - Parameters:
    ///   - levels: So many levels further in than now, or further out if negative.
    ///   - lines: Those that are shown.
    static func target(
        of id: Int, at y: CGFloat, levels: Int, in draft: RuleDraft, lines: [RuleDraft.Line], frames: [Int: CGRect]
    ) -> Target? {
        guard let dragged = lines.first(where: { $0.id == id }) else { return nil }
        // A closed group has no place between its rules, so its own row stands for its end.
        if let line = lines.first(where: { line in
            frames[line.id].map { abs(y - $0.midY) < $0.height / 4 } == true && !lines.contains { $0.parent?.id == line.id }
        }), case .group(_, let rows) = line.row.content {
            let place = RuleDraft.Place(groupID: line.id, index: rows.count)
            return draft.canMove(id, to: place) ? Target(place: place, mark: .group(line.id)) : nil
        }
        // Nothing goes before the outermost group.
        let gap = max(1, lines.firstIndex { frames[$0.id].map { y < $0.midY } == true } ?? lines.count)
        let wanted = dragged.depth + levels
        let nearest = places(before: gap, in: lines).min { abs($0.depth - wanted) < abs($1.depth - wanted) }
        guard let nearest, draft.canMove(id, to: nearest.place) else { return nil }
        return Target(place: nearest.place, mark: .line(below: lines[gap - 1].id, depth: nearest.depth))
    }

    /// All places between a row and the one above it, from the inside out.
    private static func places(before gap: Int, in lines: [RuleDraft.Line]) -> [(place: RuleDraft.Place, depth: Int)] {
        var line = lines[gap - 1]
        // Right below the line of an open group is only its first place.
        if gap < lines.count, lines[gap].parent?.id == line.id {
            return [(RuleDraft.Place(groupID: line.id, index: 0), line.depth + 1)]
        }
        var places: [(place: RuleDraft.Place, depth: Int)] = []
        while let parent = line.parent {
            places.append((RuleDraft.Place(groupID: parent.id, index: line.number), line.depth))
            guard line.number == line.siblingCount, let outer = lines.first(where: { $0.id == parent.id }) else { break }
            line = outer
        }
        return places
    }
}
