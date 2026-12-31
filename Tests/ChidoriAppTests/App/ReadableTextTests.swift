// Scenarios: features/app/readable-text.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A view as macOS draws it, in a window that is never shown. A point has two pixels, whatever
/// display this Mac has: tests count the pixels of letters.
@MainActor
final class DrawnView {
    private let window: PretendWindow
    private let host: NSView
    private let bitmap: NSBitmapImageRep

    /// - Parameter isInFront: macOS draws controls paler in all other windows.
    init(
        _ view: some View, width: CGFloat, height: CGFloat, _ appearance: NSAppearance.Name, isInFront: Bool = false
    ) async throws {
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: .titled, backing: .buffered, defer: false)
        window.pixelsPerPoint = 2
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        describeScrolledContent()
        host = NSHostingView(rootView: view
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.accessibilityEnabled, true))
        window.contentView = host
        if isInFront { window.isInFront = true }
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

    /// The texts that VoiceOver finds, with the contrast and the place that each has.
    func texts() -> [(text: String, contrast: Double, frame: NSRect)] {
        var found: [(String, Double, NSRect)] = []
        func collect(_ element: NSObject) {
            // Rows of AppKit's lists don't answer.
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if element.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.staticText.rawValue,
               let frame = element.value(forKey: "accessibilityFrame") as? NSRect,
               let text = element.value(forKey: "accessibilityValue") as? String {
                found.append((
                    text, contrast(in: host.convert(window.convertFromScreen(frame), from: nil)), frame))
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        collect(host)
        return found
    }

    /// The headings and texts of the right panel, with the contrast that each has. Its rows are
    /// views of their own in AppKit's list, so each view is asked for what is in it.
    ///
    /// The fields are left out: their hints have the gray of the numbers (`CountStyle`).
    func textsInPanel() -> [(text: String, contrast: Double)] {
        // SwiftUI has no role for a row whose parts are read as one, such as "New: Boats".
        let roles = [NSAccessibility.Role.staticText, .unknown].map(\.rawValue) + ["AXHeading"]
        var found: [(String, Double)] = []
        func collect(_ element: NSObject) {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if !(element is NSView), let role = element.value(forKey: "accessibilityRole") as? String, roles.contains(role),
               let frame = element.value(forKey: "accessibilityFrame") as? NSRect,
               let text = ["accessibilityLabel", "accessibilityValue"]
                   .compactMap({ element.value(forKey: $0) as? String }).first(where: { !$0.isEmpty }) {
                found.append((text, contrast(in: host.convert(window.convertFromScreen(frame), from: nil))))
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        all(host).forEach(collect)
        return found
    }

    /// Where these texts of the panel are.
    func textsInPanel(named name: String) -> [NSRect] {
        var found: [NSRect] = []
        func collect(_ element: NSObject) {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if !(element is NSView), let frame = element.value(forKey: "accessibilityFrame") as? NSRect,
               ["accessibilityLabel", "accessibilityValue"].contains(where: { element.value(forKey: $0) as? String == name }) {
                found.append(frame)
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        all(host).forEach(collect)
        return found
    }

    /// Where the panel has what VoiceOver reads with this name, or with one that begins like
    /// that, in the points of the picture.
    func frameInPanel(_ name: String) throws -> NSRect {
        func find(_ element: NSObject, _ fits: @escaping (String) -> Bool) -> NSRect? {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return nil }
            if !(element is NSView), ["accessibilityLabel", "accessibilityValue"].contains(where: {
                (element.value(forKey: $0) as? String).map { fits($0) } == true
            }), let frame = element.value(forKey: "accessibilityFrame") as? NSRect {
                return host.convert(window.convertFromScreen(frame), from: nil)
            }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap { find($0, fits) }.first
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let views = all(host)
        let frame = views.lazy.compactMap { find($0) { $0 == name } }.first
            ?? views.lazy.compactMap { find($0) { $0.hasPrefix(name) } }.first
        return try #require(frame, "\(name)")
    }

    /// Where the checkbox of a keyword is in the Keyword List.
    func keywordBox(_ path: String) throws -> NSRect {
        func find(_ element: NSObject) -> NSRect? {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return nil }
            if let box = KeywordBox(element, of: path) { return host.convert(window.convertFromScreen(box.frame), from: nil) }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(find).first
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return try #require(all(host).lazy.compactMap(find).first, "the box of \(path)")
    }

    /// The colors of a part of the view, from left to right and from top to bottom.
    func pixels(in frame: NSRect) -> [CellPicture.Pixel] {
        var pixels: [CellPicture.Pixel] = []
        forEachRun(in: frame) { color, _, _, count in pixels += Array(repeating: color, count: count) }
        return pixels
    }

    /// The most frequent color in a part of the view, which is the background.
    func background(in frame: NSRect) -> CellPicture.Pixel? {
        var counts: [CellPicture.Pixel: Int] = [:]
        forEachRun(in: frame) { color, _, _, count in counts[color, default: 0] += count }
        return counts.max { $0.value < $1.value }?.key
    }

    /// Where the text in a part of the view begins, and how many of its pixels are text.
    func text(in frame: NSRect) -> (start: Double, pixels: Int) {
        guard let background = background(in: frame) else { return (0, 0) }
        var (start, pixels) = (Double.infinity, 0)
        forEachRun(in: frame) { color, x, _, count in
            if color.contrast(to: background) >= 3 {
                start = min(start, x)
                pixels += count
            }
        }
        return (start, pixels)
    }

    /// The heights at which something has a color and not only a tone of gray.
    func coloredHeights() -> [Double] {
        var heights: [Double] = []
        forEachRun(in: host.bounds) { color, _, y, _ in
            if color.saturation > 0.4 { heights.append(y) }
        }
        return heights
    }

    /// Goes through each row in runs of equal pixels, from where the run begins. A window has
    /// up to two million pixels but few runs, and it takes long to convert the color of each.
    private func forEachRun(
        in frame: NSRect, _ body: (CellPicture.Pixel, _ x: Double, _ y: Double, _ pixels: Int) -> Void
    ) {
        guard let data = bitmap.bitmapData else { return }
        let scale = Double(bitmap.pixelsWide) / host.bounds.width
        let area = frame.intersection(host.bounds)
        let columns = Int(area.minX * scale)..<Int(area.maxX * scale)
        let size = bitmap.bitsPerPixel / 8
        for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
            let line = data + y * bitmap.bytesPerRow
            var start = columns.lowerBound
            while start < columns.upperBound {
                var end = start + 1
                while end < columns.upperBound, memcmp(line + start * size, line + end * size, size) == 0 { end += 1 }
                defer { start = end }
                guard let color = bitmap.colorAt(x: start, y: y)?.usingColorSpace(.sRGB) else { continue }
                func byte(_ part: CGFloat) -> UInt8 { UInt8((min(max(part, 0), 1) * 255).rounded()) }
                body(.init(
                    red: byte(color.redComponent), green: byte(color.greenComponent), blue: byte(color.blueComponent)
                ), Double(start) / scale, Double(y) / scale, end - start)
            }
        }
    }

    /// The contrast of what is at the right of each row in the lists: why a folder couldn't
    /// be read, or the other spelling. The path at the left and a button at the right don't
    /// count.
    func textsInLists() -> [Double] {
        func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
            (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
        }
        return views(NSTableView.self, in: host).enumerated().flatMap { number, list in
            (0..<list.numberOfRows).map { row in
                let frame = list.convert(list.rect(ofRow: row), to: host).insetBy(dx: 5, dy: 2)
                // Only the folders, which come first, have buttons, and their reasons are at the start.
                return contrast(in: NSRect(
                    x: number == 0 ? frame.minX : frame.midX, y: frame.minY,
                    width: frame.width / 2, height: frame.height))
            }
        }
    }

    var middle: Double {
        contrast(in: NSRect(x: host.bounds.midX - 60, y: host.bounds.midY - 10, width: 120, height: 20))
    }

    /// Between the most frequent color, which is the background, and the one that differs
    /// most from it. The edges of letters are paler.
    func contrast(in frame: NSRect) -> Double {
        var counts: [CellPicture.Pixel: Int] = [:]
        forEachRun(in: frame) { color, _, _, count in counts[color, default: 0] += count }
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
        try await check(SettingsView(model: settings), width: 420, height: 1_200, expecting: "All copies from today")
        try await check(
            SettingsView(model: PreviewFixtures.makeModelWithoutThumbnailCache()),
            width: 420, height: 1_100, expecting: "chidori can't use its cache")
        let notOpened = PreviewFixtures.makeStartupFailureModel()
        try await check(
            SettingsView(model: notOpened), width: 420, height: 980,
            expecting: MessageKind.problem.spoken(try #require(notOpened.catalogBackupUnavailableReason)))

        let shuffled = PreviewFixtures.makeShuffledModel()
        let draft = try #require(await shuffled.makeShuffleSettingsDraft())
        try await check(ShuffleSettingsView(
            draft: draft, makeSeed: { draft.seed }, onApply: { _ in }, onCancel: {}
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
        try await check(EmptyFolderText(model: empty, contents: try #require(empty.openContents)), expecting: "No photos")
        let broken = PreviewFixtures.makeFailureModel()
        broken.phase = .ready(try #require(settings.environment))
        try await check(LibraryFolderListView(model: broken), expecting: "No folders yet")
        try await check(
            FolderContentsView(model: broken, snapshot: try #require(settings.currentSnapshot)),
            expecting: "Couldn't load this folder")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func everyTextInTheRightPanelIsReadable(appearance: NSAppearance.Name) async throws {
        /// - Parameter expected: Texts that have to be there, so that the test can't pass
        ///   without having measured them.
        func check(
            _ model: AppModel, expecting expected: [String], sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            // So high that each half of the panel shows everything in it, and cuts off no text.
            let drawn = try await DrawnView(RightPanel(model: model), width: RightPanel.width, height: 1_800, appearance)
            defer { drawn.close() }
            let texts = drawn.textsInPanel()
            for text in ["Keywording", "Recent Keywords", "Keyword List"] + expected {
                #expect(texts.contains { $0.text.hasPrefix(text) }, "\(text)", sourceLocation: sourceLocation)
            }
            let pale = texts.filter { $0.contrast < 4.5 }.map { "\($0.text): \($0.contrast.formatted())" }
            #expect(Set(pale).sorted() == [], sourceLocation: sourceLocation)
        }
        func makeModel(selecting names: [String] = ["beach.jpg", "sunset.jpg"]) async throws -> AppModel {
            let (model, _) = try makeKeywordModel()
            model.expandsKeywordList = true
            await model.readKeywordTree()
            try model.select(names)
            await model.readKeywords(of: model.itemsForKeywords)
            return model
        }
        try await check(try await makeModel(selecting: []), expecting: [KeywordText.nothingSelected])
        try await check(try await makeModel(selecting: ["harbor.jpg"]), expecting: [
            KeywordText.noKeywords, KeywordText.noRecentKeywords,
        ])

        let tooMany = try await makeModel()
        tooMany.selection = MediaSelection(Set(1...Int64(AppModel.labelLimit + 1)), activeID: 1)
        try await check(tooMany, expecting: [KeywordText.tooMany])

        let typing = try await makeModel()
        await typing.addKeywords((1...10).map { "Boats \($0)" }.joined(separator: ","))
        // The recent ones change only once other photos are selected.
        try typing.select(["forest.jpg"])
        await typing.readKeywords(of: typing.itemsForKeywords)
        typing.typeKeywords("Sea, Boats")
        typing.keywordList.text = "xyz"
        typing.chooseKeyword(.existing(try typing.keywordID("Family")))
        try await check(typing, expecting: [
            KeywordText.chooseFieldName, "New keyword Sea", String(KeywordText.hidden(2).prefix(7)), KeywordText.noneFound,
        ])

        let choosing = try await makeModel()
        choosing.startChoosingKeyword()
        try await check(choosing, expecting: [KeywordText.chooseHelp])

        let problem = try await makeModel()
        await problem.addKeywords("Italy >")
        try await check(problem, expecting: [try #require(problem.keywordEntry.problem)])

        let question = try await makeModel()
        question.keywordEntry.text = "Travel > Rome"
        question.addKeywordText()
        await waitUntil { question.keywordQuestions != nil }
        try await check(question, expecting: ["“Rome” already exists"])
    }

    /// VoiceOver reads these another way, so they are found by their place.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func textsBesideOthersAreReadable(appearance: NSAppearance.Name) async throws {
        let failed = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
        let details = try await DrawnView(
            LibraryDetails(model: failed, snapshot: try #require(failed.currentSnapshot)) { _ in },
            width: 560, height: 700, appearance)
        defer { details.close() }
        let rows = details.textsInLists()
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
