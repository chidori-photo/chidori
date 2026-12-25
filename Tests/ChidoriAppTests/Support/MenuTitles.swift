#if DEBUG
import AppKit
import SwiftUI

/// The items as macOS shows them. A separator is a dash.
@MainActor
func menuTitles(_ menu: NSMenu) -> [String] {
    menu.update()
    return menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
}

/// The same for what chidori adds to a menu.
@MainActor
func menuTitles(_ items: some View) -> [String] {
    menuTitles(NSHostingMenu(rootView: items))
}
#endif
