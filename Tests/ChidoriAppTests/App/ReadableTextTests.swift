// Scenarios: features/app/readable-text.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A view as macOS draws it, in a window that is never shown.
@MainActor
private final class DrawnView {
    private let window: NSWindow
    private let host: NSView
    private let bitmap: NSBitmapImageRep

    init(_ view: some View, width: CGFloat, height: CGFloat, _ appearance: NSAppearance.Name) async throws {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        describeScrolledContent()
        host = NSHostingView(rootView: view
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.accessibilityEnabled, true))
        window.contentView = host
        for _ in 0..<5 {
            window.layoutIfNeeded()
            await waitUntilMainThreadIsIdle()
        }
        bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
    }

    func close() {
        window.close()
    }

    /// The texts that VoiceOver finds, with the contrast that each has.
    func texts() -> [(text: String, contrast: Double)] {
        var found: [(String, Double)] = []
        func collect(_ element: NSObject) {
            // Rows of AppKit's lists don't answer.
            guard element.responds(to: Selector(("accessibilityRole"))) else { return }
            if element.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.staticText.rawValue,
               let frame = element.value(forKey: "accessibilityFrame") as? NSRect,
               let text = element.value(forKey: "accessibilityValue") as? String {
                found.append((text, contrast(in: host.convert(window.convertFromScreen(frame), from: nil))))
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        collect(host)
        return found
    }

    /// The contrast of what is at the right of each row in the lists: why a folder couldn't
    /// be read, or the other spelling. The path at the left and a button at the right don't
    /// count.
    func trailingTextsInLists() -> [Double] {
        func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
            (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
        }
        return views(NSTableView.self, in: host).enumerated().flatMap { number, list in
            (0..<list.numberOfRows).map { row in
                // Only the folders, which come first, have a button.
                let frame = list.convert(list.rect(ofRow: row), to: host).insetBy(dx: number == 0 ? 75 : 5, dy: 2)
                return contrast(in: NSRect(x: frame.midX, y: frame.minY, width: frame.width / 2, height: frame.height))
            }
        }
    }

    var middle: Double {
        contrast(in: NSRect(x: host.bounds.midX - 60, y: host.bounds.midY - 10, width: 120, height: 20))
    }

    /// Between the most frequent color, which is the background, and the one that differs
    /// most from it. The edges of letters are paler.
    private func contrast(in frame: NSRect) -> Double {
        let scale = Double(bitmap.pixelsWide) / host.bounds.width
        let area = frame.intersection(host.bounds)
        guard !area.isEmpty else { return 1 }
        var counts: [CellPicture.Pixel: Int] = [:]
        for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
            for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                func byte(_ part: CGFloat) -> UInt8 { UInt8((min(max(part, 0), 1) * 255).rounded()) }
                counts[.init(
                    red: byte(color.redComponent), green: byte(color.greenComponent), blue: byte(color.blueComponent)
                ), default: 0] += 1
            }
        }
        guard let background = counts.max(by: { $0.value < $1.value })?.key else { return 1 }
        return counts.keys.map { $0.contrast(to: background) }.max() ?? 1
    }
}

extension WindowTests {
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func everyTextIsReadable(appearance: NSAppearance.Name) async throws {
        /// - Parameter expected: A text that has to be there, so that the test can't pass
        ///   with an empty view.
        func check(
            _ view: some View, width: CGFloat = 960, height: CGFloat = 500, expecting expected: String,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            let drawn = try await DrawnView(view, width: width, height: height, appearance)
            defer { drawn.close() }
            let texts = drawn.texts()
            #expect(texts.contains { $0.text.hasPrefix(expected) }, sourceLocation: sourceLocation)
            #expect(texts.filter { $0.contrast < 4.5 }.map(\.text) == [], sourceLocation: sourceLocation)
        }
        let settings = PreviewFixtures.makeModel()
        var backups = PreviewFixtures.overdueCatalogBackupStatus
        backups.iCloud = ICloudCopyStatus(isOn: true, lastCopy: .now)
        settings.catalogBackupStatus = backups
        try await check(SettingsView(model: settings), width: 420, height: 760, expecting: "Keeps the five newest")
        let notOpened = PreviewFixtures.makeStartupFailureModel()
        try await check(
            SettingsView(model: notOpened), width: 420, height: 640,
            expecting: try #require(notOpened.catalogBackupUnavailableReason))

        let shuffled = PreviewFixtures.makeShuffledModel()
        let draft = try #require(await shuffled.makeShuffleSettingsDraft())
        try await check(ShuffleSettingsView(
            draft: draft, presets: shuffled.shufflePresets, makeSeed: { draft.seed },
            onPresetsChange: { _ in }, onApply: { _ in }, onCancel: {}
        ), width: 520, height: 820, expecting: String(ShuffleText.seedExplanation.prefix(20)))

        let failed = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
        let details = LibraryDetails(model: failed, snapshot: try #require(failed.currentSnapshot)) { _ in }
        try await check(details, width: 560, height: 700, expecting: "chidori uses the first name")

        try await check(AppShellView(model: PreviewFixtures.makeNoRootModel()), expecting: "Choose the folder")
        let noKeywords = PreviewFixtures.makeNoRootModel()
        // Without a catalog that is read when the list appears.
        noKeywords.environment = nil
        noKeywords.filtering.keywords = try KeywordTree([])
        try await check(FilterKeywordList(model: noKeywords), width: 300, height: 200, expecting: "There are no keywords")
        // On its own, because glass is beside it in the window, and only the window server
        // can draw what is with glass.
        let empty = PreviewFixtures.makeModel(selection: .emptyFolder)
        try await check(EmptyFolderText(contents: try #require(empty.openContents)), expecting: "No supported")
        let broken = PreviewFixtures.makeFailureModel()
        broken.phase = .ready(try #require(settings.environment))
        try await check(LibraryFolderListView(model: broken), expecting: "No folders yet")
        try await check(
            FolderContentsView(model: broken, snapshot: try #require(settings.currentSnapshot)),
            expecting: "Couldn't load this folder")
    }

    /// VoiceOver reads these another way, so they are found by their place.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func textsBesideOthersAreReadable(appearance: NSAppearance.Name) async throws {
        let failed = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
        let details = try await DrawnView(
            LibraryDetails(model: failed, snapshot: try #require(failed.currentSnapshot)) { _ in },
            width: 560, height: 700, appearance)
        defer { details.close() }
        let rows = details.trailingTextsInLists()
        #expect(rows.count > 3)
        #expect(rows.allSatisfy { $0 >= 4.5 }, "\(rows)")

        let model = PreviewFixtures.makeModel()
        model.selection = MediaSelection()
        model.loupe = LoupeState()
        let loupe = try await DrawnView(
            LoupeView(model: model, contents: try #require(model.folderContents)),
            width: 400, height: 300, appearance)
        defer { loupe.close() }
        #expect(loupe.middle >= 4.5)

        let startup = try await DrawnView(
            AppShellView(model: PreviewFixtures.makeStartupFailureModel()), width: 960, height: 500, appearance)
        defer { startup.close() }
        #expect(startup.middle >= 4.5)
    }
}
#endif
