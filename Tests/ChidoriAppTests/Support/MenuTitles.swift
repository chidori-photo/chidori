#if DEBUG
import AppKit
import SwiftUI

/// The items as macOS shows them. A separator is a dash.
@MainActor
func menuTitles(_ menu: NSMenu) -> [String] {
    menu.update()
    return menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
}

/// The titles of the items that can't be used, with what their tooltips say. SwiftUI lets a
/// submenu open even then, and everything in it is gray.
@MainActor
func grayItems(_ menu: NSMenu) -> [String: String] {
    menu.update()
    let gray = menu.items.filter { item in
        item.submenu?.update()
        let hasUsableItems = item.submenu?.items.contains { $0.isEnabled && !$0.isSectionHeader }
        return !item.isSeparatorItem && !(item.isEnabled && hasUsableItems != false)
    }
    return Dictionary(uniqueKeysWithValues: gray.map { ($0.title, $0.toolTip ?? "") })
}

/// The titles of the items with a check mark in the menu that this item opens.
@MainActor
func checkedItems(in title: String, of menu: NSMenu) -> [String]? {
    menu.update()
    let submenu = menu.items.first { $0.title == title }?.submenu
    submenu?.update()
    return submenu?.items.filter { $0.state == .on }.map(\.title)
}

/// The same for what chidori adds to a menu.
@MainActor
func menuTitles(_ items: some View) -> [String] {
    menuTitles(NSHostingMenu(rootView: items))
}
#endif
