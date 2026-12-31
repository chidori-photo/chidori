#if DEBUG
import AppKit

/// One element as macOS gives it to VoiceOver.
///
/// What a view was told isn't enough: AppKit makes elements of its own for the rows and
/// cells of a table, and a text field or an image is read through its `cell`, which stays
/// an element when the view is hidden. So this follows the children from the outside in.
@MainActor
struct ExposedElement {
    let role: String
    /// What VoiceOver says about it: its label, or else its text.
    let text: String
    let value: String?
    let children: [ExposedElement]

    init(_ element: NSObject) {
        func string(_ attribute: NSAccessibility.Attribute, _ property: String) -> String? {
            let found = Self.value(of: element, attribute, property)
            let text = (found as? NSAttributedString)?.string ?? found as? String
            return text?.isEmpty == false ? text : nil
        }
        role = string(.role, "accessibilityRole") ?? ""
        value = string(.value, "accessibilityValue")
        text = string(.description, "accessibilityLabel") ?? value ?? ""
        children = Self.children(of: element).map(ExposedElement.init)
    }

    /// Views answer through properties. The row of a table and the cell of a text field
    /// answer through the older attributes, and a view gets those wrong.
    private static func hasProperties(_ element: NSObject) -> Bool {
        element is NSView || !element.responds(to: NSSelectorFromString("accessibilityIsIgnored"))
    }

    /// Not every element says in its type which properties it has, so they are asked for
    /// by name.
    private static func value(
        of element: NSObject, _ attribute: NSAccessibility.Attribute, _ property: String
    ) -> Any? {
        guard hasProperties(element) else {
            return element.accessibilityAttributeValue(attribute)
        }
        return element.responds(to: NSSelectorFromString(property)) ? element.value(forKey: property) : nil
    }

    /// Those that aren't elements are replaced by what is in them.
    private static func children(of element: NSObject) -> [NSObject] {
        let children = value(of: element, .children, "accessibilityChildren") as? [NSObject] ?? []
        return children.flatMap { child in
            let isElement = hasProperties(child)
                ? child.value(forKey: "accessibilityElement") as? Bool == true
                : !child.accessibilityIsIgnored()
            return isElement ? [child] : self.children(of: child)
        }
    }

    /// This element and everything in it, from the outside in.
    var all: [ExposedElement] { [self] + children.flatMap(\.all) }

    /// The rows of a list or tree.
    static func rows(of table: NSTableView) -> [ExposedElement] {
        let rows = table.accessibilityAttributeValue(.rows) as? [NSObject] ?? []
        return rows.map(ExposedElement.init)
    }
}
#endif
