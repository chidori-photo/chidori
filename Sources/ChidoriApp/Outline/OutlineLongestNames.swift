import Foundation

/// What the longest name of each level needs, with what stands at the end of its row. Only rows count
/// that the list has: what is inside a closed node doesn't.
///
/// The next layout brings it up to date, once for all changes since the last one, and not while the user
/// drags the edge of the list.
@MainActor
struct OutlineLongestNames {
    /// The first is for the top level.
    private(set) var widths: [CGFloat] = []
    private var isOutdated = false
    private var mayNeedLess = false
    /// A name counts only up to this width, about 90 letters, so that a single one can't make the list endless.
    private static let limit: CGFloat = 600

    /// Names, rows or what stands at their end are different now.
    mutating func rowsChanged() { isOutdated = true }

    /// Rows are gone, so that the names may need less than before. A mark or a number that is gone isn't
    /// enough: a list that is scrolled to its end would move.
    mutating func rowsAreGone() { mayNeedLess = true }

    /// Goes through the rows if something has changed.
    ///
    /// - Parameters:
    ///   - isOpen: Gets only boxes with children.
    ///   - roomAtEnd: What stands at the end of a row needs this much.
    mutating func update<ID>(
        from boxes: [OutlineNodeBox<ID>], isOpen: (OutlineNodeBox<ID>) -> Bool,
        roomAtEnd: (OutlineNodeBox<ID>) -> CGFloat
    ) {
        update { count in
            @MainActor func measure(_ boxes: [OutlineNodeBox<ID>], level: Int) {
                for box in boxes {
                    let name = box.nameWidth ?? NameWidth.of(box.title)
                    box.nameWidth = name
                    count(level, name, roomAtEnd(box))
                    if !box.children.isEmpty, isOpen(box) {
                        measure(box.children, level: level + 1)
                    }
                }
            }
            measure(boxes, level: 0)
        }
    }

    /// The same for rows of any kind.
    ///
    /// - Parameter goThroughRows: Gets a function to call for each row, with its level, the width of its
    ///   name and what stands at its end.
    mutating func update(_ goThroughRows: ((_ level: Int, _ name: CGFloat, _ roomAtEnd: CGFloat) -> Void) -> Void) {
        guard isOutdated else {
            return
        }
        isOutdated = false
        var longest: [CGFloat] = []
        goThroughRows { level, name, roomAtEnd in
            while longest.count <= level { longest.append(0) }
            longest[level] = max(longest[level], min(name, Self.limit) + roomAtEnd)
        }
        if !mayNeedLess {
            for (level, name) in widths.enumerated() where longest.indices.contains(level) {
                longest[level] = max(longest[level], name)
            }
        }
        mayNeedLess = false
        widths = longest
    }
}
