import AppKit
import SwiftUI
import ChidoriServices

/// The entries of the event log, one in each row, with a heading for each day.
///
/// AppKit's table and not SwiftUI's `Table`, because new rows come in at the top, and only here what
/// the user is reading can stay where it is.
struct EventLogTable: NSViewRepresentable {
    let events: [ShownEvent]
    let today: Date
    let calendar: Calendar
    @Binding var selectedIDs: Set<Int64>
    /// How wide the column for the text is, whenever that changes (`textWidth`).
    let onTextRoom: (Double) -> Void
    let onGoToFolder: (LoggedFolder) -> Void
    let onShowCategory: (EventCategory) -> Void
    let onShowFolder: (LoggedFolder) -> Void

    /// How wide the column has to be to show all of an entry's text.
    static func textWidth(of event: ShownEvent) -> Double {
        // The distances in the cell, and the symbol of a warning or an error with the one after it.
        let around = EventLogText.symbol(of: event.severity) == nil ? 8.0 : 32
        return NSAttributedString(string: event.text, attributes: [.font: NSFont.role(.text)]).size().width + around
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = context.coordinator.table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.view = self
        context.coordinator.show(events, today: today)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        fileprivate enum Column: String { case time, kind, text, folder }
        private static let heading = NSUserInterfaceItemIdentifier("day")

        var view: EventLogTable
        let table = EventTable()
        /// Where Copy puts the rows. A test has one of its own.
        var pasteboard = NSPasteboard.general
        private(set) var rows = DayRows()
        private var today = Date.distantPast
        private var textRoom = 0.0
        private var isShowing = false

        init(_ view: EventLogTable) {
            self.view = view
            super.init()
            for (column, title, width) in [
                (Column.time, "Time", 80.0), (.kind, "Category", 100), (.text, "Event", 400), (.folder, "Folder", 220),
            ] {
                let new = NSTableColumn(identifier: .init(column.rawValue))
                new.title = title
                new.width = width
                new.minWidth = 60
                new.resizingMask = column == .text ? [.autoresizingMask, .userResizingMask] : .userResizingMask
                table.addTableColumn(new)
            }
            // Only the text takes part in it.
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.allowsMultipleSelection = true
            table.allowsColumnReordering = false
            // The heading of the day in view stays at the top (`isGroupRow`).
            table.floatsGroupRows = true
            // Every entry is equally high, and macOS gives the headings a height and a distance of its own.
            table.rowHeight = 20
            table.style = .fullWidth
            table.dataSource = self
            table.delegate = self
            table.menu = NSMenu()
            table.menu?.delegate = self
            table.copyRows = { [weak self] in self?.copy(rows: $0) }
            table.target = self
            table.doubleAction = #selector(openClicked)
            table.openRow = { [weak self] in self?.goToFolder(ofRow: $0) }
            table.setAccessibilityLabel("Event log")
        }

        /// Shows other entries. What the user is reading stays where it is: the row at the top does if
        /// he has scrolled, and also the first one while something is selected.
        func show(_ new: [ShownEvent], today: Date) {
            guard new != rows.events || today != self.today else {
                select()
                return
            }
            let place = topEntry()
            self.today = today
            rows = DayRows(new, calendar: view.calendar)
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
        ///
        /// If a heading is there, it is the entry below it: a new one can get another heading.
        private func topEntry() -> (id: Int64, offset: CGFloat)? {
            guard let clip = table.enclosingScrollView?.contentView, rows.count > 0 else { return nil }
            let top = clip.bounds.minY + clip.contentInsets.top
            // Not `row(at:)`, which finds the heading that floats there. Higher than the distance above a heading,
            // which belongs to no row.
            let row = table.rows(in: NSRect(x: 0, y: max(0, top), width: 1, height: 40)).location
            guard top > 0 || !table.selectedRowIndexes.isEmpty,
                  let first = [row, row + 1].first(where: { rows.event(at: $0) != nil }),
                  let event = rows.event(at: first) else { return nil }
            return (event.id, top - table.rect(ofRow: first).minY)
        }

        private func scroll(_ place: (id: Int64, offset: CGFloat)) {
            guard let row = rows.row(ofOrAfter: place.id), let clip = table.enclosingScrollView?.contentView else { return }
            table.layoutSubtreeIfNeeded()
            let top = table.rect(ofRow: row).minY + place.offset - clip.contentInsets.top
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: top), size: clip.bounds.size)).origin)
            table.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        private func select() {
            let rows = IndexSet(view.selectedIDs.compactMap(rows.row(of:)))
            guard rows != table.selectedRowIndexes else { return }
            isShowing = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            isShowing = false
        }

        // MARK: - Rows

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        /// macOS draws such a row over the whole width, and it stays at the top until the next one comes.
        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows.day(at: row) != nil }

        /// So Select All and the arrow keys leave the headings out.
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows.day(at: row) == nil }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            if let day = rows.day(at: row) {
                let cell = tableView.makeView(withIdentifier: Self.heading, owner: nil) as? EventCell ?? EventCell(Self.heading)
                cell.show(heading: EventLogText.heading(for: day, today: today, calendar: view.calendar))
                return cell
            }
            guard let column = column.flatMap({ Column(rawValue: $0.identifier.rawValue) }),
                  let event = rows.event(at: row) else { return nil }
            let id = NSUserInterfaceItemIdentifier(column.rawValue)
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? EventCell ?? EventCell(id)
            cell.show(event, column)
            return cell
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let width = table.tableColumns.first(where: { $0.identifier.rawValue == Column.text.rawValue })?.width,
                  width != textRoom else { return }
            textRoom = width
            // Later, because SwiftUI can be laying out its views now, and must not be told of a change then.
            Task { view.onTextRoom(width) }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isShowing else { return }
            view.selectedIDs = Set(table.selectedRowIndexes.compactMap { rows.event(at: $0)?.id })
        }

        // MARK: - Going to the folder

        @objc private func openClicked() { goToFolder(ofRow: table.clickedRow) }

        /// Nothing happens for a heading, and for an entry without a folder.
        private func goToFolder(ofRow row: Int) {
            if let folder = rows.event(at: row)?.folder { view.onGoToFolder(folder) }
        }

        // MARK: - Copying and the context menu

        private func copy(rows: IndexSet) {
            let text = rows.compactMap { self.rows.event(at: $0)?.copiedText }.joined(separator: "\n")
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }

        /// The rows that a menu is about: all that are selected if the clicked one is among them.
        private var clickedRows: IndexSet {
            let row = table.clickedRow
            return table.selectedRowIndexes.contains(row) ? table.selectedRowIndexes : [row]
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let event = rows.event(at: table.clickedRow) else { return }
            // Gray without a folder. It isn't left out, because it is what a double-click does.
            menu.autoenablesItems = false
            let goToFolder = MenuAction(title: AppModel.goToFolderTitle) { [view] in event.folder.map(view.onGoToFolder) }
            goToFolder.isEnabled = event.folder != nil
            menu.addItem(goToFolder)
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
    var openRow: (Int) -> Void = { _ in }

    /// Return does what a double-click does. With several rows nobody could say which folder is meant.
    override func keyDown(with event: NSEvent) {
        // The second one is the Enter key beside the numbers.
        guard event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}" else {
            return super.keyDown(with: event)
        }
        if selectedRowIndexes.count == 1 { openRow(selectedRow) }
    }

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
        // A longer text ends with "…", and the pointer shows all of it. For a folder, that is the whole path.
        field.lineBreakMode = .byTruncatingTail
        field.allowsExpansionToolTips = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.font = .role(.text)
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ event: ShownEvent, _ column: EventLogTable.Coordinator.Column) {
        field.stringValue = switch column {
        case .time: event.time
        case .kind: event.kind
        case .text: event.text
        case .folder: event.folder?.name ?? ""
        }
        if column == .time {
            field.font = .monospacedDigitSystemFont(ofSize: NSFont.role(.text).pointSize, weight: .regular)
        }
        toolTip = column == .folder ? event.folder?.path : nil
        field.allowsExpansionToolTips = column != .folder
        let name = column == .text ? EventLogText.name(of: event.severity) : nil
        symbol.image = column == .text
            ? EventLogText.symbol(of: event.severity).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: name) } : nil
        symbol.toolTip = name
        symbol.isHidden = symbol.image == nil
    }

    func show(heading: String) {
        field.stringValue = heading
        field.font = .role(.heading)
        symbol.isHidden = true
    }
}
