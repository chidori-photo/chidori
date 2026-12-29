#if DEBUG || CHIDORI_BENCH
import AppKit
import SwiftUI
import ChidoriPersistence
import ChidoriServices
@testable import ChidoriApp

/// How long the window of a full event log takes to show its first entries, and a search its answer.
@MainActor
enum EventLogBench {
    static let entryCount = 50_000

    static func run(in directory: URL) throws {
        let eventLog = AppEventLog(directory: { directory })
        var isFilled = false
        Task {
            do { try await fill(directory) } catch { fatalError("\(error)") }
            isFilled = true
        }
        while !isFilled { Bench.runLoop(for: 0.05) }
        let file = directory.appendingPathComponent("event-log.sqlite")
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64 ?? 0
        print("\nThe event log with \(entryCount) entries (\(size / 1_000_000) MB), in ms (5 runs each).\n")
        print("| | First entries, median | Longest | All, median | Longest | Found | Main thread busy at once (CPU) |")
        print("|---|---:|---:|---:|---:|---:|---:|")
        try measure("Open the window", eventLog) { _ in }
        try measure("Search for a frequent text", eventLog) { $0.search = "photos" }
        try measure("Search for the oldest entry", eventLog) { $0.search = "folder 49999." }
        try measure("Search for something that isn't there", eventLog) { $0.search = "meadow" }
        try measure("Warnings and errors", eventLog) { $0.level = .warnings }
        try measure("Everything together", eventLog) {
            $0.search = "folder 4"
            $0.categories = [.changes]
            $0.when = .last30Days
            $0.folder = try? .init("Library/Trips")
        }
    }

    private static func fill(_ directory: URL) async throws {
        let store = try EventLogDatabase(directory: directory, replacing: false)
        let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
        let events = (0..<entryCount).map { number in
            // The newest one is last, half a year in all.
            let time = now - Int64(entryCount - number) * 300_000
            let isWarning = number % 500 == 0
            return EventToSave(StoredEvent(
                startedAt: time, endedAt: time, lastAt: time, severity: isWarning ? .warning : .routine, run: 1,
                kind: isWarning ? "chidori.entries-missing" : "changes.labels",
                contents: isWarning ? #"{"count":\#(number)}"# : """
                    {"action":{"label":"red","name":"set-label"},"changes":1,"firstChange":1,"folder":{"id":7,\
                    "path":"Library/Trips/A folder with a long name/And one more inside it, folder \(entryCount - number)"},\
                    "lastChange":1,"photos":\(number)}
                    """))
        }
        _ = try await store.save(events)
        await store.close()
    }

    private static func measure(
        _ name: String, _ eventLog: AppEventLog, _ choose: (inout EventLogFilter) -> Void
    ) throws {
        var first: [Double] = [], all: [Double] = []
        var found = 0
        let block = LongestBlock()
        var busy = 0.0
        for _ in 0..<5 {
            let browser = EventLogBrowser(log: eventLog.log, texts: EventLogText(labels: .colors))
            choose(&browser.filter)
            let window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 1_000, height: 560), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            let start = DispatchTime.now().uptimeNanoseconds
            func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
            block.watch {
                window.contentView = NSHostingView(rootView: EventLogView(browser))
                window.orderBack(nil)
                while browser.events.isEmpty, !browser.isComplete { Bench.runLoop(for: 0.001) }
                first.append(elapsed())
                while !browser.isComplete { Bench.runLoop(for: 0.001) }
                all.append(elapsed())
                Bench.runLoop(for: 0.1)
            }
            busy = max(busy, block.longest)
            found = browser.events.count
            window.contentView = nil
            window.close()
        }
        print("| \(name) | " + String(
            format: "%.0f | %.0f | %.0f | %.0f | %d | %.1f |", first.sorted()[2], first.max() ?? 0, all.sorted()[2],
            all.max() ?? 0, found, busy))
    }
}
#endif
