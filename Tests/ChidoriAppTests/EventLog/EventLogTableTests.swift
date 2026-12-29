// Covers features/app/find-in-event-log.feature: the table with its headings, in a window nobody sees.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import TestSupport
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let hour: Int64 = 60 * 60 * 1_000

/// The window of the event log, twenty minutes past eleven in the evening.
@MainActor
private final class LogWindow {
    let window: PretendWindow
    let store = FakeEventLogStore()
    let log: EventLog
    let browser: EventLogBrowser
    let table: NSTableView
    private(set) var shownFolders: [String] = []

    /// - Parameter count: Entries that are there from the start, one every two hours. Every third has no
    ///   folder.
    init(entries count: Int) async throws {
        let store = store
        let now = Date(timeIntervalSince1970: 1_798_500_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let last = Int64(now.timeIntervalSince1970) * 1_000
        _ = try await store.save((0..<count).map { index in
            EventToSave(Self.event(at: last - Int64(count - index) * 2 * hour, index))
        })
        // What comes next is an hour later, on the next day.
        log = EventLog(clock: FakeClock(last + hour), failed: { _ in }, openStore: { _ in store })
        browser = EventLogBrowser(log: log, texts: EventLogText(labels: .colors), now: { now }, calendar: calendar)
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 400), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var shown: (String) -> Void = { _ in }
        window.contentView = NSHostingView(rootView: EventLogView(browser, showFolder: {
            shown($0.path)
            return $0.path.hasSuffix("0") ? .gone(name: $0.name) : nil
        }))
        window.layoutIfNeeded()
        func find(_ view: NSView?) -> NSTableView? {
            (view as? NSTableView) ?? view?.subviews.lazy.compactMap(find).first
        }
        table = try #require(find(window.contentView))
        shown = { [weak self] in self?.shownFolders.append($0) }
        let browser = browser
        await waitUntil { browser.isComplete && browser.events.count == count }
        await waitUntilMainThreadIsIdle()
        window.makeFirstResponder(table)
    }

    private static func event(at time: Int64, _ number: Int) -> StoredEvent {
        number % 3 == 0
            ? StoredEvent(startedAt: time, endedAt: time, lastAt: time, run: 1, kind: "chidori.quit", contents: "{}")
            : StoredEvent(
                startedAt: time, endedAt: time, lastAt: time, run: 1, kind: "changes.labels",
                contents: #"{"changes":1,"firstChange":1,"lastChange":1,"photos":2,"folder":{"path":"Library/Trip \#(number)"}}"#)
    }

    func close() { window.close() }

    func row(of id: Int64?) throws -> Int {
        let id = try #require(id)
        return try #require(DayRows(browser.events, calendar: browser.calendar).row(of: id))
    }

    var headings: IndexSet { IndexSet((0..<table.numberOfRows).filter { table.delegate?.tableView?(table, isGroupRow: $0) == true }) }

    /// How far below the header an entry is.
    func height(of id: Int64) throws -> CGFloat {
        let clip = try #require(table.enclosingScrollView?.contentView)
        return table.rect(ofRow: try row(of: id)).minY - clip.bounds.minY
    }

    func press(_ key: String, _ code: UInt16) throws {
        table.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
    }

    /// As a right-click opens it.
    func menu(ofRow row: Int) throws -> NSMenu {
        table.scrollRowToVisible(row)
        let frame = table.convert(table.rect(ofRow: row), to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 300, y: frame.midY), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(table.menu(for: event))
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu
    }
}

@MainActor
extension WindowTests {
    @Test func selectingAllAndCopyingLeaveTheHeadingsOut() async throws {
        let log = try await LogWindow(entries: 60)
        defer { log.close() }
        #expect(log.headings.count == 6 && log.table.numberOfRows == 66)
        log.table.selectAll(nil)
        #expect(log.table.selectedRowIndexes == IndexSet(0..<66).subtracting(log.headings))
        #expect(log.browser.selectedIDs.count == 60)
        // Never the real one: the user can have something in it.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try #require(log.table.delegate as? EventLogTable.Coordinator).pasteboard = pasteboard
        (log.table as? EventTable)?.copy(nil)
        let lines = pasteboard.string(forType: .string)?.split(separator: "\n")
        #expect(lines?.count == 60)
        #expect(lines?.allSatisfy { $0.contains("2026") } == true, "each line has its day")
    }

    /// Down from the last entry of a day goes to the first one of the day before, and up goes back.
    @Test func theArrowKeysSkipTheHeadings() async throws {
        let log = try await LogWindow(entries: 60)
        defer { log.close() }
        let heading = try #require(log.headings.dropFirst().first)
        log.table.selectRowIndexes([heading - 1], byExtendingSelection: false)
        try log.press("\u{f701}", 125)
        #expect(log.table.selectedRowIndexes == [heading + 1])
        try log.press("\u{f700}", 126)
        #expect(log.table.selectedRowIndexes == [heading - 1])
    }

    /// In the middle of a day, at a heading, with an entry selected at the top, and far down, where macOS only
    /// guesses how high all rows above are. The new entry begins a day of its own, so two rows come.
    @Test(arguments: [(60, 0.0), (60, 130), (60, 262), (60, 455), (2_500, 262), (2_500, 20_000), (2_500, 51_000)])
    func whatIsReadStaysInPlaceWhenAnEntryBeginsADay(count: Int, scrolled: Double) async throws {
        let log = try await LogWindow(entries: count)
        defer { log.close() }
        let clip = try #require(log.table.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: scrolled - clip.contentInsets.top))
        log.table.enclosingScrollView?.reflectScrolledClipView(clip)
        if scrolled == 0 { log.browser.selectedIDs = [59] }
        await waitUntilMainThreadIsIdle()
        let rows = DayRows(log.browser.events, calendar: log.browser.calendar)
        let inView = log.table.rows(in: log.table.visibleRect)
        let ids = (inView.lowerBound..<inView.upperBound).compactMap { rows.event(at: $0)?.id }
        try #require(ids.count > 8)
        let before = try ids.map(log.height(of:))
        log.log.record(.quit)
        await waitUntil { log.browser.events.count == count + 1 }
        await waitUntilMainThreadIsIdle()
        #expect(log.table.numberOfRows == rows.count + 2)
        #expect(try ids.map(log.height(of:)) == before)
        if scrolled == 0 { #expect(try log.table.selectedRowIndexes == [log.row(of: 59)]) }
    }

    @Test func returnAndTheContextMenuGoToTheFolder() async throws {
        let log = try await LogWindow(entries: 12)
        defer { log.close() }
        let (withFolder, without, gone) = (log.browser.events[0], log.browser.events[2], log.browser.events[1])
        try #require(withFolder.folder != nil && without.folder == nil && gone.folder?.path == "Library/Trip 10")
        log.table.selectRowIndexes([try log.row(of: withFolder.id)], byExtendingSelection: false)
        try log.press("\r", 36)
        #expect(log.shownFolders == ["Library/Trip 11"])
        // A double-click ends here too, after AppKit has found the row.
        #expect(log.table.doubleAction != nil && log.table.target === log.table.delegate)

        // It isn't the selected one.
        let menu = try log.menu(ofRow: try log.row(of: gone.id))
        #expect(menuTitles(menu) == ["Go to Folder", "Copy", "-", "Show Only This Category", "Show Only This Folder"])
        menu.performActionForItem(at: 0)
        #expect(log.shownFolders == ["Library/Trip 11", "Library/Trip 10"])
        #expect(log.browser.folderProblem == .gone(name: "Trip 10"))
        #expect(log.browser.selectedIDs == [withFolder.id])

        log.table.selectRowIndexes([try log.row(of: without.id)], byExtendingSelection: false)
        #expect(log.browser.folderProblem == nil, "it was about another entry")
        try log.press("\r", 36)
        #expect(try log.menu(ofRow: try log.row(of: without.id)).items.first?.isEnabled == false)
        #expect(try log.menu(ofRow: 0).items.isEmpty, "a heading")
        log.table.selectAll(nil)
        try log.press("\r", 36)
        #expect(log.shownFolders.count == 2)
    }
}
#endif
