// Scenario: VoiceOver says what got a label in features/labeling/color-labels.feature.
#if DEBUG
import Testing
import ChidoriDomain
@testable import ChidoriApp

extension WindowTests {
    @Test func voiceOverSaysHowManyPhotosGotALabel() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let model = app.model
        try await app.select("beach.jpg")
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }

        await model.chooseSelectedItemLabel(.green)
        #expect(await announcements.said(in: app) == ["Green label set for 1 photo or video"])
        await model.chooseSelectedItemLabel(.green)
        #expect(await announcements.said(in: app) == ["Note: Nothing changed, because it already has a green label"])
        await model.chooseSelectedItemLabel(nil)
        #expect(await announcements.said(in: app) == ["Label removed from 1 photo or video"])

        model.selectAllItems(activating: nil)
        let count = model.selection.count
        try #require(count > 1)
        _ = await announcements.said(in: app)
        await model.chooseSelectedItemLabel(.blue)
        try #require(model.labelToConfirm == nil)
        #expect(await announcements.said(in: app) == ["Blue label set for \(count) photos and videos"])
        await model.chooseSelectedItemLabel(nil)
        #expect(await announcements.said(in: app) == ["Label removed from \(count) photos and videos"])

        // The label menu, the selection and the grid are drawn anew.
        app.window.appearance = .init(named: .darkAqua)
        await model.refreshLibrary()
        #expect(await announcements.said(in: app) == [])
    }

    /// The label hides the photo, so another one is selected.
    @Test(arguments: [false, true])
    func voiceOverSaysTheLabelAndTheNextPhotoAtOnce(isLoupe: Bool) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let model = app.model
        model.toggleFilterLabel(.red)
        model.toggleFilterLabel(.purple)
        await model.waitForFilter()
        try await app.select("beach.jpg")
        if isLoupe {
            model.openLoupe()
        }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)

        // Finding the photos can take longer than an announcement waits for others.
        var saidBefore: SpokenText?
        model.filtering.whilePlacing = { saidBefore = model.spokenText }
        await model.chooseSelectedItemLabel(.green)
        #expect(saidBefore == nil)
        await waitUntil { model.selectedItem?.displayName == "clip.mkv" }
        let next = isLoupe ? try #require(model.selectedItem.map(LoupeText.description)) : "clip.mkv selected"
        #expect(await announcements.said(in: app) == ["Green label set for 1 photo or video. \(next)."])
    }

    @Test func voiceOverSaysHowManyFoldersGotALabel() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let model = app.model
        let folders = model.folderRows.map(\.folder).filter { !$0.isMissing }
        try #require(folders.count > 2)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }

        await model.setFolderLabel(.yellow, for: FolderLabelMenu(folders: [folders[1]]))
        #expect(await announcements.said(in: app) == ["Yellow label set for 1 folder"])
        await model.setFolderLabel(.red, for: FolderLabelMenu(folders: folders))
        #expect(await announcements.said(in: app) == ["Red label set for \(folders.count) folders"])
        await model.setFolderLabel(nil, for: FolderLabelMenu(folders: folders))
        #expect(await announcements.said(in: app) == ["Label removed from \(folders.count) folders"])
    }

    @Test func voiceOverSaysOnlyWhyALabelWasNotSet() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let model = app.model
        let folder = try #require(model.folderRows.first).folder
        let gone = try Folder(
            id: 999_999, volumeID: folder.volumeID, parentID: folder.id,
            path: try RelativePath("Library/Gone"), indexState: .indexed, lastCheckedAt: 5)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }

        // Another label is still being saved, so this one does nothing.
        model.isUpdatingLabel = true
        await model.setFolderLabel(.red, for: FolderLabelMenu(folders: [folder]))
        #expect(await announcements.said(in: app) == [])
        model.isUpdatingLabel = false

        await model.setFolderLabel(.red, for: FolderLabelMenu(folders: [folder, gone]))
        #expect(await announcements.said(in: app) == [
            "Red label set for 1 of 2 folders. Problem: \(AppModel.LabelActionError.folderNotFound.userMessage)",
        ])
        await model.setFolderLabel(.red, for: FolderLabelMenu(folders: [gone, folder]))
        #expect(await announcements.said(in: app) == ["Problem: \(AppModel.LabelActionError.folderNotFound.userMessage)"])

        let tooMany = AppModel.labelLimit + 1
        model.selection = MediaSelection(Set(1...Int64(tooMany)), activeID: 1)
        _ = await announcements.said(in: app)
        await model.setSelectedItemLabel(.red)
        #expect(await announcements.said(in: app) == ["Problem: \(AppModel.LabelActionError.tooManyItems(tooMany).userMessage)"])
    }
}
#endif
