// Scenarios: features/labeling/own-label-names.feature
#if DEBUG
import AppKit
import SQLite3
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The labels with these names, and the others called by their color.
private func labels(_ names: [(ChidoriDomain.Label, String)]) throws -> ColorLabelText {
    ColorLabelText(names: try names.reduce(LabelNames()) { try $0.naming($1.0, LabelName($1.1)) })
}

/// As long as a name can be.
private let longName = "Print large and matt for the grandparents in Italy"
/// One for each label, so that every place has to deal with the worst.
private let longNames = ChidoriDomain.Label.allCases.enumerated().map { ($1, "\($0) \(longName)".prefix(50).description) }

@MainActor
private extension AppModel {
    /// Types a name in Settings and presses Return.
    func call(_ label: ChidoriDomain.Label, _ name: String) async {
        labelNaming.type(name, for: label)
        saveLabelName(label, isAgain: true)
        await newestChange?.value
    }
}

// MARK: - Words

@MainActor
@Test func everyTextUsesTheUsersNameOfALabel() throws {
    let text = try labels([(.blue, "To print")])
    #expect(text.name(for: .blue) == "To print")
    #expect(text.shortText(for: .blue) == "To print")
    #expect(text.labelText(for: .blue) == "To print (blue label)")
    #expect(text.labelTextInSentence(for: .blue) == "To print (blue label)")
    #expect(text.menuText(for: .blue, isShort: false) == "To print")
    #expect(text.changed(.blue, "3 photos") == "To print (blue label) set for 3 photos")
    #expect(text.accessibilityLabel(parts: ["a.jpg"], label: .blue) == "a.jpg, To print (blue label)")
    let question = AppModel.LabelToConfirm(label: .blue, selection: MediaSelection(Set(1...200), activeID: 1))
    #expect(question.title(text) == "Set the color label “To print” for 200 photos and videos?")
    #expect(UndoText.name(.setLabel(.blue), labels: text) == "Set Label “To print”")
    #expect(UndoText.name(.setLabel(.blue), namesPhotos: true, labels: text) == "Set Label “To print” on Photos")
    #expect(UndoText.failure(.setLabel(.blue), .undo, labels: text)
        == "Couldn't undo “Set Label ‘To print’”. Try again.")
    #expect(UndoText.alreadyLabeled(.blue, 1, labels: text)
        == "Nothing changed, because it already has the label “To print”")
    #expect(UndoText.alreadyLabeled(.blue, 2, labels: text)
        == "Nothing changed, because all of them already have the label “To print”")
    #expect(FilterText.summary(MediaFilter(labels: [nil, .red, .blue]), in: nil, labels: text)
        == "No label or Red or To print")

    // The others, and no label, are called as before.
    for label in [nil, .red, .yellow, .green, .purple] as [ChidoriDomain.Label?] {
        #expect(text.labelText(for: label) == ColorLabelText.colors.labelText(for: label))
        #expect(text.shortText(for: label) == ColorLabelText.colors.shortText(for: label))
        #expect(text.tooltip(for: label) == nil)
    }
    #expect(text.labelTextInSentence(for: .red) == "red label")
    #expect(text.menuText(for: .red, isShort: false) == "Red label")
    #expect(UndoText.name(.setLabel(.red), labels: text) == "Set Red Label")
    #expect(UndoText.alreadyLabeled(.red, 1, labels: text) == "Nothing changed, because it already has a red label")
    #expect(AppModel.LabelToConfirm(label: .red, selection: MediaSelection(Set(1...200), activeID: 1)).title(text)
        == "Set the color label Red for 200 photos and videos?")
}

// MARK: - Below photos

/// The line below a photo, and whether AppKit cuts it off: then it offers a larger frame.
@MainActor
private func caption(of shown: CellOnScreen) throws -> (field: NSTextField, isCutOff: Bool) {
    _ = try shown.picture()
    let field = try #require(shown.cell.view.subviews.compactMap { $0 as? NSTextField }.last)
    let cell = try #require(field.cell)
    return (field, cell.expansionFrame(withFrame: field.bounds, in: field) != .zero)
}

@MainActor
@Test(arguments: CellPlace.allCases)
func aLongNameOfALabelLeavesTheCellAsItIs(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let text = try labels(longNames)
    shown.show(try cellItem(), try loadedThumbnail(.square))
    _ = try shown.picture()
    let frames = shown.cell.view.subviews.map(\.frame)
    for rating in [Rating.unrated, .stars(.five), .rejected] {
        for item in [
            try cellItem(label: .blue, rating: rating), try cellItem(isMissing: true, label: .blue, rating: rating),
            try cellItem(kind: .video, label: .blue, rating: rating),
        ] {
            shown.show(item, try loadedThumbnail(.square), labels: text)
            _ = try shown.picture()
            #expect(shown.cell.view.frame.size == place.cellSize)
            #expect(shown.cell.view.subviews.map(\.frame) == frames)
            let field = try caption(of: shown).field
            // Something after the dot, so that nobody has only the color.
            let afterDot = try #require(field.stringValue.split(separator: "● ").last)
            // Before a state, the smallest filmstrip has only room for the number.
            #expect(afterDot.hasPrefix(item.isMissing ? "3" : "3 P"), "\(field.stringValue)")
            #expect(shown.cell.tooltip(over: field) == "\(text.name(for: .blue)) (blue label)")
        }
    }
    // Used again for another photo.
    shown.show(try cellItem(label: .red), try loadedThumbnail(.square))
    #expect(!shown.cell.tooltip(over: try caption(of: shown).field).contains("label"))
}

@MainActor
@Test(arguments: [CellPlace.smallestInGrid, .largestInGrid, .largestInFilmstrip])
func aMissingPhotoSaysSoAfterTheLongNameOfItsLabel(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let text = try labels(longNames)
    shown.show(try cellItem(isMissing: true, label: .blue), labels: text)
    let (field, isCutOff) = try caption(of: shown)
    #expect(!isCutOff, "\(field.stringValue)")
    if place == .largestInGrid {
        #expect(field.stringValue == "● \(longNames[3].1) · Missing", "it has room for all of it")
    } else {
        #expect(field.stringValue.hasSuffix("… · Missing"), "\(field.stringValue)")
        // As much of the name as fits: with a few more letters, it wouldn't.
        let line = NSMutableAttributedString(attributedString: field.attributedStringValue)
        let end = (line.string as NSString).range(of: "…")
        try #require(end.location != NSNotFound)
        line.replaceCharacters(in: end, with: "mm…")
        #expect(line.size().width > field.bounds.width - 8, "\(field.stringValue)")
    }

    // A short one stays whole, and so do the colors.
    shown.show(try cellItem(isMissing: true, label: .blue), labels: try labels([(.blue, "Done")]))
    #expect(try caption(of: shown).field.stringValue == "● Done · Missing")
    shown.show(try cellItem(isMissing: true, label: .purple), labels: text)
    #expect(try caption(of: shown).field.stringValue.contains("Missing"))
    shown.show(try cellItem(isMissing: true, label: .purple))
    #expect(try caption(of: shown).field.stringValue == "● Purple · Missing")
}

/// The smallest filmstrip has no room for the whole state, not even beside a color. There, a name
/// takes no more from it than the color of the same label. Everywhere else, the state is whole
/// unless the color cuts it off too.
@MainActor
@Test(arguments: CellPlace.allCases)
func aNameOfALabelTakesNoMoreFromAStateThanItsColor(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    /// How far the state is from the start of the line.
    func start(_ field: NSTextField) throws -> CGFloat {
        let line = field.attributedStringValue
        let state = (line.string as NSString).range(of: "Missing")
        try #require(state.location != NSNotFound, "\(line.string)")
        return line.attributedSubstring(from: NSRange(location: 0, length: state.location)).size().width
    }
    for (kind, rating, selection) in [
        (MediaKind.photo, Rating.unrated, ThumbnailCollectionItem.SelectionState.none),
        (.photo, .stars(.five), .active), (.video, .rejected, .none),
    ] {
        shown.cell.selectionState = selection
        for label in ChidoriDomain.Label.allCases {
            let item = try cellItem(kind: kind, isMissing: true, label: label, rating: rating)
            shown.show(item)
            let besideColor = try start(try caption(of: shown).field)
            for name in [longName, "Done", "WWW"] {
                shown.show(item, labels: try labels([(label, name)]))
                let (field, isCutOff) = try caption(of: shown)
                let besideName = try start(field)
                #expect(!isCutOff || besideName <= besideColor + 0.5, "\(field.stringValue), \(label)")
            }
        }
    }
}

@MainActor
@Test func theSmallestFilmstripHasAsMuchOfANameAsOfAColor() throws {
    let shown = CellOnScreen(.filmstrip)
    defer { shown.close() }
    func line(_ label: ChidoriDomain.Label, _ name: String) throws -> (text: String, isCutOff: Bool) {
        shown.show(try cellItem(isMissing: true, label: label), labels: try labels([(label, name)]))
        let (field, isCutOff) = try caption(of: shown)
        return (field.stringValue, isCutOff)
    }
    // No wider than "Purple", so it stays whole.
    #expect(try line(.purple, "Done").text == "● Done · Missing")
    let long = try line(.purple, longName).text
    #expect(long.hasPrefix("● Pr") && long.hasSuffix("… · Missing"), "\(long)")
    // Not even the first picture is as narrow as "Red". It stays, because a label is never only a color.
    #expect(try line(.red, "🖼️🖼️🖼️").text == "● 🖼️… · Missing")
    #expect(shown.cell.tooltip(over: shown.cell.line) == "🖼️🖼️🖼️ (red label)")
    #expect(shown.cell.view.accessibilityLabel()?.contains("🖼️🖼️🖼️ (red label)") == true)
}

/// A long name before a state is another text at every width that a cell can have.
@MainActor
@Test func theLinesBelowPhotosAreMadeOnceAndNotKeptWithoutALimit() {
    var lines = CaptionCache<Int>()
    var madeCount = 0
    var mostKept = 0
    for width in 0..<3 * CaptionCache<Int>.limit {
        for _ in 0..<2 {
            let line = lines.text(for: width) {
                madeCount += 1
                return NSAttributedString(string: "\(width)")
            }
            if line.string != "\(width)" { Issue.record("\(line.string) instead of \(width)") }
        }
        mostKept = max(mostKept, lines.count)
    }
    #expect(madeCount == 3 * CaptionCache<Int>.limit)
    #expect(mostKept <= CaptionCache<Int>.limit)
}

/// A cell gets its size only after its texts, and another one with the window.
@MainActor
@Test func aWiderCellHasMoreOfALongName() throws {
    let shown = CellOnScreen(.largestInGrid)
    defer { shown.close() }
    let item = try cellItem(isMissing: true, label: .blue)
    shown.show(item, labels: try labels(longNames))
    let wide = try caption(of: shown).field.stringValue
    shown.cell.view.frame.size.width = CellPlace.smallestInGrid.cellSize.width
    let narrow = try caption(of: shown).field.stringValue
    #expect(narrow.count < wide.count, "\(narrow), \(wide)")
    #expect(narrow.hasSuffix("… · Missing"))
    shown.cell.view.frame.size.width = CellPlace.largestInGrid.cellSize.width
    #expect(try caption(of: shown).field.stringValue == wide)
}

// MARK: - The folder tree

@MainActor
@Test func aLongLabelNameTakesNoMoreRoomFromAFolderThanAColor() throws {
    let row = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    func widths(_ title: String, _ detail: OutlineDetail) throws -> (title: CGFloat, detail: CGFloat) {
        row.configure(title: title, detail: detail)
        row.layoutSubtreeIfNeeded()
        let fields = row.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        return (
            try #require(fields.first { $0.stringValue == title }).frame.width,
            try #require(fields.first { $0.stringValue == detail.text }).frame.width)
    }
    let own = try labels(longNames).outlineDetail(for: .blue)
    let folder = "2024-08-17 Summer holidays with the whole family"
    let beside = try widths(folder, own)
    #expect(beside.detail <= OutlinePresentationMetrics.detailWidth + 4, "with the edges of a text field")
    #expect(beside.title >= (try widths(folder, ColorLabelText.colors.outlineDetail(for: .purple))).title - 10)
    // A short folder name is whole, and leaves the rest to the label.
    let short = try widths("Trips", own)
    #expect(short.detail > 100)
    #expect(row.toolTip == "Trips\n\(own.text) (blue label)")
    #expect(row.accessibilityLabel() == "Trips, \(own.text) (blue label)")
    row.configure(title: "Trips", detail: ColorLabelText.colors.outlineDetail(for: .blue))
    #expect(row.toolTip == "Trips")
}

// MARK: - The window

@MainActor
private extension HostedApp {
    func photoCell(_ index: Int, in view: NSCollectionView) throws -> ThumbnailCollectionItem {
        try #require(view.item(at: IndexPath(item: index, section: 0)) as? ThumbnailCollectionItem)
    }

    /// The lines with a label below the photos, in the grid or in the filmstrip.
    func labelLines(in view: NSCollectionView) -> [String] {
        view.visibleItems().flatMap { cell in
            cell.view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        }.filter { $0.contains("●") }
    }

    func folderRow(_ row: Int) throws -> OutlineRowCellView {
        try #require(try folderTree().view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineRowCellView)
    }

    /// The buttons of the filter bar for the labels, by name, from left to right.
    func filterLabels() throws -> [(name: String, frame: NSRect)] {
        try controls(["AXButton"], inside: "Color labels").sorted { $0.value.minX < $1.value.minX }
            .map { ($0.key, $0.value) }
    }
}

extension WindowTests {
    @Test func aNewNameOfALabelIsEverywhereAtOnce() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        app.model.filtering.showsBar = true
        // Like the open folder, it has the red label.
        try await app.select("beach.jpg")
        let tree = try app.folderTree()
        let labeledRow = try #require((0..<tree.numberOfRows).first {
            (try? app.folderRow($0).detailText) == "Red"
        })
        let grid = try app.grid()
        #expect(app.labelLines(in: grid).contains("● Red label"))

        await app.model.call(.red, "To print")
        await app.settle()

        #expect(app.labelLines(in: grid).contains("● To print"))
        #expect(!app.labelLines(in: grid).contains { $0.contains("Red") })
        #expect(app.labelLines(in: try #require(app.filmstrip)).contains("● To print"))
        #expect(try app.folderRow(labeledRow).detailText == "To print")
        #expect(try app.folderRow(labeledRow).accessibilityLabel()?.hasSuffix("To print (red label)") == true)
        #expect(try app.menus().keys.contains("To print (red label)"), "the menu in the toolbar")
        #expect(try app.filterLabels().map(\.name)
            == ["No label", "To print (red label)", "Yellow label", "Green label", "Blue label", "Purple label"])
        let selectedID = try #require(app.model.selectedItemID)
        let index = try #require(app.model.openContents?.snapshot.itemIDs.firstIndex(of: selectedID))
        let spoken = try #require(try app.photoCell(index, in: grid).view.accessibilityLabel())
        #expect(spoken.contains("To print (red label)"))

        // The menus: the menu bar's, the folder tree's, and the one of a photo.
        func titles(_ title: String, _ items: some View) throws -> [String] {
            let menu = NSHostingMenu(rootView: items)
            menu.update()
            return menuTitles(try #require(menu.items.first { $0.title == title }?.submenu, "\(title)"))
        }
        let expected = ["No label", "To print (red label)", "Yellow label", "Green label", "Blue label", "Purple label"]
        #expect(try titles("Color Label", PhotoMenuItems(model: app.model))
            == expected + ["-"] + expected.map { "\($0), then next photo" })
        #expect(try titles("Filter by Color Label", GridMenuItems(model: app.model)) == expected)
        #expect(try titles("Folder Color Label", LibraryMenuItems(model: app.model)) == expected)
        let folder = try #require(app.model.folderMenu(for: app.model.selectedFolderIDs).first { $0.title == "Color Label" })
        #expect(folder.submenu.map(\.title) == expected)
        #expect(folder.submenu.compactMap { $0.image?.accessibilityDescription } == Array(expected.dropFirst()))

        // What a filter is made of, once the bar is hidden and when it is saved.
        app.model.toggleFilterLabel(.red)
        await app.model.waitForFilter()
        app.model.filtering.showsBar = false
        await app.settle()
        #expect(try app.texts().contains("Filter: To print"))
        app.model.askToSaveFilter()
        #expect(app.model.collections.filterToSave?.text.hasSuffix("fit the filter: To print.") == true)
        app.model.collections.filterToSave = nil

        // And back.
        await app.model.call(.red, "  ")
        await app.settle()
        #expect(app.labelLines(in: grid).contains("● Red label"))
        #expect(try app.folderRow(labeledRow).detailText == "Red")
    }

    @Test func voiceOverAndUndoSayTheNameOfTheLabel() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        await app.model.call(.blue, "To print")
        try await app.select("beach.jpg")
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        await app.model.setSelectedItemLabel(.blue)
        #expect(await announcements.said(in: app).joined().contains("To print (blue label) set for"))
        #expect(app.model.undoMenu.undo == "Set Label “To print”")
        #expect(app.model.selectedItem?.colorLabel == .blue)

        await app.model.setSelectedItemLabel(.blue)
        #expect(app.model.undoReport?.text == "Nothing changed, because it already has the label “To print”.")
        _ = await announcements.said(in: app)

        await app.model.setFolderLabel(.blue, for: app.model.selectionLabelMenu)
        #expect(await announcements.said(in: app).joined().contains("To print (blue label) set for"))
        app.model.loupe = LoupeState()
        await app.settle()
        #expect(app.model.selectionAnnouncement?.contains("To print (blue label)") == true)
    }

    /// In windows that have room for names, only for letters, and for as little as possible.
    @Test(arguments: [1_700, 1_440, HostedApp.smallest.width])
    func longLabelNamesMoveNothingInTheBars(width: Double) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: width, height: 850))
        defer { app.close() }
        app.model.filtering.showsBar = true
        try await app.select("beach.jpg")
        for (label, name) in zip(ChidoriDomain.Label.allCases, ["W", "X", "Y", "Z", "V"]) { await app.model.call(label, name) }
        await app.settle()
        let menuName = "Color label for beach.jpg"
        let toolbar = try app.photoToolbar()
        // The menu is in the middle of a place that keeps its size.
        let middle = try #require(toolbar[menuName]).midX
        for (label, name) in longNames { await app.model.call(label, name) }
        await app.settle()
        let withLongNames = try app.photoToolbar()
        let menu = try #require(withLongNames[menuName])
        #expect(withLongNames.filter { $0.key != menuName } == toolbar.filter { $0.key != menuName })
        #expect(abs(menu.midX - middle) <= 1)
        for (name, frame) in toolbar where name != menuName { #expect(!frame.intersects(menu), "\(name)") }

        let grid = try app.gridFrame()
        let buttons = try app.filterLabels()
        #expect(buttons.count == 6)
        for (one, next) in zip(buttons, buttons.dropFirst()) { #expect(one.frame.maxX <= next.frame.minX) }
        let filter = try app.controls(["AXButton", "AXMenuButton", "AXPopUpButton"], inside: "Filter")
        #expect(filter["Clear Filter"] != nil && filter["Keywords"] != nil)
        for (name, frame) in filter {
            let frame = app.window.convertFromScreen(frame)
            #expect(frame.minX >= grid.minX && frame.maxX <= grid.maxX, "\(name)")
        }
        let last = try #require(buttons.last)
        for (name, frame) in filter where !buttons.contains(where: { $0.name == name }) {
            #expect(frame.minX >= last.frame.maxX, "\(name)")
        }
        // A tooltip has the whole name wherever it is cut off or only a letter.
        let blue = app.window.convertFromScreen(try #require(buttons.first { $0.name.contains("blue") }).frame)
        #expect(try app.tooltip(at: NSPoint(x: blue.midX, y: blue.midY))
            == "Show photos with \(longNames[3].1) (blue label)")
        #expect(try app.tooltip(at: NSPoint(x: menu.midX, y: menu.midY))
            == "Color label for beach.jpg: \(longNames[0].1) (red label)")
    }
}

extension WindowTests {
    /// The letters are those of the colors, so the narrow bar looks the same with every name. In a
    /// wide one, the names are there.
    @Test func aNarrowFilterBarLooksTheSameWithOwnNames() async throws {
        func picture(width: CGFloat, _ names: [(ChidoriDomain.Label, String)]) async throws -> Data {
            let model = PreviewFixtures.makeModel()
            for (label, name) in names { await model.call(label, name) }
            model.filtering.showsBar = true
            let window = PretendWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: FilterBar.height),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: FilterBar(model: model).frame(width: width))
            window.contentView = host
            for _ in 0..<3 {
                window.layoutIfNeeded()
                await waitUntilMainThreadIsIdle()
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try #require(bitmap.tiffRepresentation)
        }
        let own: [(ChidoriDomain.Label, String)] = [(.blue, "To print"), (.red, "To do"), (.green, "🖼️")]
        #expect(try await picture(width: 700, own) == picture(width: 700, []))
        #expect(try await picture(width: 1_200, own) != picture(width: 1_200, []))
    }
}

/// A grid without anything else that could update it.
private struct LoneGrid: View {
    let model: AppModel
    let contents: OpenFolderContents

    var body: some View {
        ThumbnailGridView(
            model: model, source: contents.source, snapshot: contents.snapshot, loadedItems: contents.loadedItems,
            accessibilityLabel: "Photos")
    }
}

extension WindowTests {
    @Test func aGridWhereNothingElseHappensShowsANewName() async throws {
        let model = PreviewFixtures.makeModel()
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: LoneGrid(model: model, contents: try #require(model.folderContents)))
        window.contentView = host
        func lines() async -> [String] {
            for _ in 0..<3 {
                window.layoutIfNeeded()
                await waitUntilMainThreadIsIdle()
            }
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return all(host).compactMap { ($0 as? NSTextField)?.stringValue }.filter { $0.contains("●") }
        }
        #expect(await lines().contains("● Red label"))
        await model.call(.red, "To print")
        #expect(await lines().contains("● To print"))
    }
}

// MARK: - Settings

/// The part of Settings for the names, in a window that is never shown.
@MainActor
private final class HostedNames {
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 420), styleMask: .titled, backing: .buffered, defer: false)
    /// The view can go while the window stays, as when macOS closes Settings.
    private let host: NSHostingView<AnyView>

    init(_ model: AppModel) async {
        window.isReleasedWhenClosed = false
        describeScrolledContent()
        host = NSHostingView(rootView: AnyView(
            Form { LabelNamesSettingsView(model: model) }.formStyle(.grouped)
                .environment(\.accessibilityEnabled, true)))
        window.contentView = host
        window.isInFront = true
        await settle()
    }

    func settle() async {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            await waitUntilMainThreadIsIdle()
        }
    }

    func field(_ color: String) throws -> NSTextField {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        // An empty field shows the color.
        return try #require(all(host).compactMap { $0 as? NSTextField }.first {
            $0.placeholderString == color.capitalized
        }, "\(color)")
    }

    /// Goes to the field and types this text in place of what is there.
    func type(_ text: String, in color: String) async throws {
        let field = try field(color)
        window.makeFirstResponder(field)
        await settle()
        let editor = try #require(field.currentEditor())
        editor.selectAll(nil)
        editor.insertText(text)
        await settle()
    }

    func pressReturn() async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(event)
        await settle()
    }

    func removeView() async {
        host.rootView = AnyView(EmptyView())
        await settle()
    }

    var texts: [String] { ExposedElement(host).all.flatMap { [$0.text, $0.value ?? ""] } }
}

private enum WayOn: CaseIterable {
    case returnKey, anotherField, otherWindow, closed
}

extension WindowTests {
    @Test(arguments: WayOn.allCases)
    fileprivate func aTypedNameIsSavedHoweverTheUserGoesOn(way: WayOn) async throws {
        let model = PreviewFixtures.makeModel()
        let settings = await HostedNames(model)
        defer { settings.window.close() }
        try await settings.type("To print", in: "blue")
        // SwiftUI names the fields only once something has asked for the window's contents.
        #expect(settings.texts.contains("Color Labels"))
        #expect(try settings.field("blue").accessibilityLabel() == "Name of the blue label")
        #expect(model.labelText.name(for: .blue) == "Blue", "the user is still typing")
        switch way {
        case .returnKey: try await settings.pressReturn()
        case .anotherField: settings.window.makeFirstResponder(try settings.field("green"))
        case .otherWindow: settings.window.isInFront = false
        case .closed: await settings.removeView()
        }
        await settings.settle()
        await model.newestChange?.value
        #expect(model.labelText.name(for: .blue) == "To print")
        #expect(try model.environment?.labelNames?.all()[.blue]?.text == "To print")
        guard way != .closed else { return }

        try await settings.type("", in: "blue")
        try await settings.pressReturn()
        await model.newestChange?.value
        #expect(model.labelText.name(for: .blue) == "Blue")
    }

    @Test func aNameThatAnotherLabelHasIsRefusedWithTheReason() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let model = app.model
        await model.call(.green, "Done")
        await model.call(.blue, "To print")
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let settings = await HostedNames(model)
        defer { settings.window.close() }

        try await settings.type(" DONE", in: "blue")
        try await settings.pressReturn()
        await model.newestChange?.value
        await settings.settle()
        let problem = "The blue label can't be called “ DONE”, because that is the green label."
        #expect(model.labelText.name(for: .blue) == "To print")
        #expect(try settings.field("blue").stringValue == " DONE")
        #expect(settings.texts.contains(problem))
        #expect(await announcements.said(in: app) == [MessageKind.problem.spoken(problem)])
        #expect(try app.texts().contains { $0.contains(problem) })

        // Going on to another field says nothing again.
        settings.window.makeFirstResponder(try settings.field("red"))
        await settings.settle()
        await model.newestChange?.value
        #expect(await announcements.said(in: app) == [])

        await model.call(.blue, String(repeating: "x", count: 51))
        #expect(model.labelNaming.problem(with: .blue)
            == "The name for the blue label is too long. It can have at most 50 characters.")
        let noLabel = ColorLabelText.colors.labelText(for: nil)
        await model.call(.blue, noLabel)
        #expect(model.labelNaming.problem(with: .blue)
            == "The blue label can't be called “\(noLabel)”, because that means having no label.")
        // Another text begins anew, and the dismissed one is forgotten.
        model.labelNaming.type("Later", for: .blue)
        #expect(model.labelNaming.problem(with: .blue) == nil)
        await model.call(.blue, "Red")
        try await app.pressButton("Dismiss Label Name Message")
        #expect(model.labelNaming.fieldText(for: .blue) == "To print")
        #expect(model.labelNaming.problem(with: .blue) == nil)
    }
}

/// Return, and leaving the field right after that or before.
@MainActor
@Test(arguments: [true, false])
func aNameIsRefusedOnlyOnceForReturnAndLeavingTheField(returnIsFirst: Bool) async {
    let model = PreviewFixtures.makeModel()
    model.labelNaming.type("Red", for: .blue)
    let spokenCount = model.spokenText?.number ?? 0
    model.saveLabelName(.blue, isAgain: returnIsFirst)
    model.saveLabelName(.blue, isAgain: !returnIsFirst)
    #expect(model.runningChangeCount == 1)
    await model.newestChange?.value
    #expect(model.labelNaming.problem(with: .blue) != nil)
    #expect(model.spokenText?.number == spokenCount + 1)

    // Return tries it again, and leaving the field doesn't.
    model.saveLabelName(.blue)
    #expect(model.runningChangeCount == 0)
    await model.call(.blue, "Red")
    #expect(model.spokenText?.number == spokenCount + 2)
}

// MARK: - The catalog

@MainActor
@Test func namesOfLabelsAreThereBeforeTheFirstPhotoAfterARelaunch() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    await browser.model.call(.blue, "To print")
    #expect(browser.model.labelText.name(for: .blue) == "To print")
    try browser.quit()
    #expect(browser.model.labelText.name(for: .blue) == "Blue", "a new model")
    // `withObservationTracking` tells of the first change: the photos must not come before.
    var hadNames: Bool?
    let model = browser.model
    withObservationTracking { _ = model.folderContents } onChange: {
        MainActor.assumeIsolated { hadNames = model.labelText.name(for: .blue) == "To print" }
    }
    await model.start()
    #expect(hadNames == true)
    #expect(model.labelNaming.fieldText(for: .blue) == "To print")
}

@MainActor
@Test func quittingSavesANameThatIsBeingTyped() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    model.labelNaming.type("To print", for: .blue)
    var answers: [Bool] = []
    try #require(!model.canQuit { answers.append($0) })
    await waitUntil { !answers.isEmpty }
    #expect(answers == [true])
    #expect(try browser.environment.labelNames?.all()[.blue]?.text == "To print")
}

/// `isBroken` is a catalog that can't be written.
@MainActor
@Test(arguments: [false, true])
func quittingStaysOpenOnceForANameThatWasRefused(isBroken: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    if isBroken {
        var database: OpaquePointer?
        let path = browser.directory.appendingPathComponent("Chidori/catalog.sqlite").path
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 60_000)
        try #require(sqlite3_exec(database, """
            CREATE TRIGGER test_failure BEFORE INSERT ON label_names BEGIN SELECT RAISE(ABORT, 'test'); END
            """, nil, nil, nil) == SQLITE_OK)
    }
    model.labelNaming.type(isBroken ? "Done" : "Red", for: .blue)
    var answers: [Bool] = []
    try #require(!model.canQuit { answers.append($0) })
    await waitUntil { !answers.isEmpty }
    #expect(answers == [false])
    #expect(model.labelNaming.problem(with: .blue) == (isBroken
        ? "Couldn't save the name “Done” for the blue label. Try again."
        : "The blue label can't be called “Red”, because that is the red label."))
    #expect(model.canQuit { answers.append($0) }, "it said so already")
}
#endif
