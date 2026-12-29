import AppKit
import SwiftUI
import ChidoriServices

/// The entries of the event log, one in each row.
///
/// AppKit's table and not SwiftUI's `Table`, because new rows come in at the top, and only here what
/// the user is reading can stay where it is.
struct EventLogTable: NSViewRepresentable {
    let events: [ShownEvent]
    @Binding var selectedIDs: Set<Int64>
    let onShowCategory: (EventCategory) -> Void
    let onShowFolder: (LoggedFolder) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = context.coordinator.table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.view = self
        context.coordinator.show(events)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        fileprivate enum Column: String, CaseIterable { case time, kind, text }

        var view: EventLogTable
        let table = EventTable()
        private(set) var events: [ShownEvent] = []
        private var isShowing = false

        init(_ view: EventLogTable) {
            self.view = view
            super.init()
            for (column, title, width) in [(Column.time, "Time", 165.0), (.kind, "Category", 100), (.text, "Event", 500)] {
                let new = NSTableColumn(identifier: .init(column.rawValue))
                new.title = title
                new.width = width
                new.minWidth = 60
                new.resizingMask = column == .text ? [.autoresizingMask, .userResizingMask] : .userResizingMask
                table.addTableColumn(new)
            }
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.allowsMultipleSelection = true
            table.allowsColumnReordering = false
            // Every row is equally high, so macOS knows the place of each without going through all.
            table.rowHeight = 20
            table.style = .fullWidth
            table.dataSource = self
            table.delegate = self
            table.menu = NSMenu()
            table.menu?.delegate = self
            table.copyRows = { [weak self] in self?.copy(rows: $0) }
            table.setAccessibilityLabel("Event log")
        }

        /// Shows other entries. What the user is reading stays where it is: the row at the top does if
        /// he has scrolled, and also the first one while something is selected.
        func show(_ new: [ShownEvent]) {
            guard new != events else {
                select()
                return
            }
            let place = topRow()
            events = new
            // Not behind the text that says that there is nothing.
            table.usesAlternatingRowBackgroundColors = !new.isEmpty
            isShowing = true
            table.reloadData()
            isShowing = false
            select()
            if let place { scroll(place) }
        }

        /// The entry at the top of what is in view, and how much of it is above that. Nil at the very
        /// top without a selection, where a new entry is to be seen.
        private func topRow() -> (id: Int64, offset: CGFloat)? {
            guard let clip = table.enclosingScrollView?.contentView else { return nil }
            let top = clip.bounds.minY + clip.contentInsets.top
            let row = table.row(at: NSPoint(x: 1, y: max(0, top)))
            guard events.indices.contains(row), top > 0 || !table.selectedRowIndexes.isEmpty else { return nil }
            return (events[row].id, top - table.rect(ofRow: row).minY)
        }

        private func scroll(_ place: (id: Int64, offset: CGFloat)) {
            guard !events.isEmpty, let clip = table.enclosingScrollView?.contentView else { return }
            // If the entry is gone, the next older one is there.
            let row = min(FoundEvents.place(of: place.id, in: events), events.count - 1)
            table.layoutSubtreeIfNeeded()
            let top = table.rect(ofRow: row).minY + place.offset - clip.contentInsets.top
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: top), size: clip.bounds.size)).origin)
            table.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        private func select() {
            let rows = IndexSet(view.selectedIDs.compactMap { id in
                let row = FoundEvents.place(of: id, in: events)
                return row < events.count && events[row].id == id ? row : nil
            })
            guard rows != table.selectedRowIndexes else { return }
            isShowing = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            isShowing = false
        }

        // MARK: - Rows

        func numberOfRows(in tableView: NSTableView) -> Int { events.count }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column = column.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
            let id = NSUserInterfaceItemIdentifier(column.rawValue)
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? EventCell ?? EventCell(id)
            cell.show(events[row], column)
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isShowing else { return }
            view.selectedIDs = Set(table.selectedRowIndexes.map { events[$0].id })
        }

        // MARK: - Copying and the context menu

        private func copy(rows: IndexSet) {
            let text = rows.map { events[$0].copiedText }.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        /// The rows that a menu is about: all that are selected if the clicked one is among them.
        private var clickedRows: IndexSet {
            let row = table.clickedRow
            guard events.indices.contains(row) else { return [] }
            return table.selectedRowIndexes.contains(row) ? table.selectedRowIndexes : [row]
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard events.indices.contains(table.clickedRow) else { return }
            let event = events[table.clickedRow]
            menu.addItem(MenuAction(title: "Copy") { [weak self, rows = clickedRows] in self?.copy(rows: rows) })
            if event.category != nil || event.folder != nil { menu.addItem(.separator()) }
            if let category = event.category {
                menu.addItem(MenuAction(title: "Show Only This Category") { [view] in view.onShowCategory(category) })
            }
            if let folder = event.folder {
                menu.addItem(MenuAction(title: "Show Only This Folder") { [view] in view.onShowFolder(folder) })
            }
        }
    }
}

/// A menu item that runs a closure.
private final class MenuAction: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func choose() { run() }
}

/// The table itself. The Edit menu's Copy and Select All find it as the view with the keyboard.
final class EventTable: NSTableView, NSMenuItemValidation {
    var copyRows: (IndexSet) -> Void = { _ in }

    @objc func copy(_ sender: Any?) { copyRows(selectedRowIndexes) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(copy(_:)) || !selectedRowIndexes.isEmpty
    }
}

/// One line of text, after a symbol if it is a warning or an error.
private final class EventCell: NSTableCellView {
    private let field = NSTextField(labelWithString: "")
    private let symbol = NSImageView()

    init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        // A longer text ends with "…", and the pointer shows all of it.
        field.lineBreakMode = .byTruncatingTail
        field.allowsExpansionToolTips = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbol.symbolConfiguration = .init(textStyle: .body)
        symbol.contentTintColor = .labelColor
        let row = NSStackView(views: [symbol, field])
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = field
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ event: ShownEvent, _ column: EventLogTable.Coordinator.Column) {
        field.stringValue = switch column {
        case .time: event.time
        case .kind: event.kind
        case .text: event.text
        }
        field.font = column == .time
            ? .monospacedDigitSystemFont(ofSize: NSFont.role(.text).pointSize, weight: .regular) : .role(.text)
        let name = column == .text ? EventLogText.name(of: event.severity) : nil
        symbol.image = column == .text
            ? EventLogText.symbol(of: event.severity).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: name) } : nil
        symbol.toolTip = name
        symbol.isHidden = symbol.image == nil
    }
}
