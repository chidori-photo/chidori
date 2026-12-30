// Covers features/labeling/when-saving-fails.feature.
#if DEBUG
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriApp
@testable import ChidoriPersistence

private let texts: [OwnChangeInTheApp: String] = {
    let keyword = "There isn't enough space on this Mac to save the change. Free some space, then try again."
    let why = "because there isn't enough space on this Mac. Free some space, then try again."
    return [
        .label: "There isn't enough space on this Mac, so no color label changed. Free some space, then try again.",
        .rating: "There isn't enough space on this Mac, so no rating changed. Free some space, then try again.",
        .addKeyword: "“Boats” wasn't added. \(keyword)",
        .removeKeyword: "“Family” wasn't removed. \(keyword)",
        .renameKeyword: keyword,
        .moveKeyword: "“Family” wasn't moved. \(keyword)",
        .deleteKeyword: keyword,
        .undo: "Couldn't undo “Set Red Label”, \(why)",
        .redo: "Couldn't redo “Set Red Label”, \(why)",
        .folderLabel: "There isn't enough space on this Mac, so the folder's color label didn't change. Free some space, then try again.",
    ]
}()

@MainActor
@Test(arguments: OwnChangeInTheApp.allCases)
func aFullMacIsNamedAndTheChangeWorksOnceThereIsSpace(change: OwnChangeInTheApp) async throws {
    let scene = try await ModelToChange(for: change, makeKeywordModel().0)
    let catalog = scene.catalog
    let before = try ownWork(catalog)
    try catalog.write { try $0.execute(sql: FullMac.begin) }

    try await change.make(in: scene)
    #expect(change.problem(in: scene.model) == texts[change])
    #expect(try ownWork(catalog) == before)

    try catalog.write { try $0.execute(sql: FullMac.end) }
    try await change.make(in: scene)
    #expect(try ownWork(catalog) != before)
}
#endif
