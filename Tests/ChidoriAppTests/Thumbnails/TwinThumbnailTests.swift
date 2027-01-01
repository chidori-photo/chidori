import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for "The grid shows the twin that I labeled", "The window learns of the twin before my change
// is done" and "Thumbnails of twins that changed places" in features/labeling/labels-and-moves.feature.

/// Files whose contents change places. All have the same size and modification time, so the
/// listing of their folder never changes.
private final class SwappingFiles: ContentHasher, ThumbnailGenerator {
    /// One hexadecimal digit for each file. Fingerprints and thumbnails show it.
    private let contents: Mutex<[String: Character]>

    init(_ contents: [String: Character]) {
        self.contents = Mutex(contents)
    }

    func swap(_ name: String, _ other: String) {
        contents.withLock { contents in
            (contents[name], contents[other]) = (contents[other], contents[name])
        }
    }

    func content(_ path: String) -> Character {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return contents.withLock { $0[name] } ?? "0"
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try ContentFingerprint(fileSize: size, sha256: String(repeating: content(path), count: 64))
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> ReadPicture {
        ReadPicture(data: Data([0xFF, 0xD8, 0xFF, 0xE0, content(path).asciiValue ?? 0, 0xFF, 0xD9]), file: nil)
    }
}

/// The window keeps pictures in memory. They have to go too when two photos turn out to have
/// changed places, with one or both of them labeled.
@MainActor
@Test(arguments: [["b.jpg"], ["b.jpg", "e.jpg"]])
func openWindowShowsTheThumbnailsOfTwinsInTheirNewPlaces(labeled: [String]) async throws {
    let names = ["b.jpg", "c.jpg", "d.jpg", "e.jpg"]
    let files = SwappingFiles(Dictionary(uniqueKeysWithValues: zip(names, "bcde")))
    let folder = try await LargeFolder(names: names, hasher: files, thumbnailGenerator: files)
    defer { folder.remove() }
    try await folder.refresh(.scheduled)
    try await folder.scrollThroughFolder()
    /// The thumbnail that the window shows for each file.
    func pictures() throws -> [Data] {
        try names.map { name in
            let item = try #require(folder.item(named: name))
            return try #require(folder.thumbnail(of: item.id))
        }
    }
    let before = try pictures()
    #expect(Set(before).count == names.count)
    for name in labeled {
        let item = try #require(folder.item(named: name))
        folder.model.selectItem(item.id)
        await folder.model.setSelectedItemLabel(.red)
        // The app reads them now. Until then, nobody knows which photo got the label.
        await waitUntil { (try? folder.environment.catalogStore.itemIDsWithDueRead(among: [item.id]).isEmpty) == true }
    }

    files.swap("b.jpg", "e.jpg")
    try await folder.refresh(.scheduled)
    // The cells in view ask for the new details first, and then for what is missing.
    folder.model.loadItemsIfNeeded(ids: try #require(folder.model.folderContents?.snapshot.itemIDs))
    await waitUntil { folder.shownNames == names }
    try await folder.scrollThroughFolder()

    #expect(try pictures() == [before[3], before[1], before[2], before[0]])
    let labels = names.map { folder.item(named: $0)?.colorLabel }
    #expect(labels == [labeled.count == 2 ? .red : nil, nil, nil, .red])
}

/// The two changed places before I labeled one, so nobody has noticed it. The large photo shows
/// the file, and once that was read again, the grid does too.
@MainActor
@Test func labelingATwinShowsThePhotoThatIsReallyInItsPlace() async throws {
    let names = ["b.jpg", "e.jpg"]
    let files = SwappingFiles(["b.jpg": "b", "e.jpg": "e"])
    let folder = try await LargeFolder(names: names, hasher: files, thumbnailGenerator: files)
    defer { folder.remove() }
    try await folder.refresh(.scheduled)
    try await folder.scrollThroughFolder()
    let item = try #require(folder.item(named: "b.jpg"))
    let other = try #require(folder.item(named: "e.jpg"))
    let pictures = [folder.thumbnail(of: item.id), folder.thumbnail(of: other.id)]
    #expect(pictures[0] != pictures[1])
    files.swap("b.jpg", "e.jpg")

    folder.model.selectItem(item.id)
    await folder.model.setSelectedItemLabel(.red)
    await waitUntil { folder.item(item.id)?.contentFingerprint?.sha256.first == "e" }
    // The cell asks for what is missing.
    if let now = folder.item(item.id) { folder.model.requestThumbnail(for: now) }
    await waitUntil { folder.thumbnail(of: item.id) == pictures[1] }
    #expect(folder.model.selection.contains(item.id))
    #expect(folder.item(named: "b.jpg")?.colorLabel == .red)
}

/// While the main thread is busy, the window can show the photo that was found before it hears that the
/// change is done. What the change says about the photo is older then. And what the window knew of it can
/// be from before chidori had read the photo, so that nothing there tells the two apart.
@MainActor
@Test(arguments: ["label", "rating", "keyword"])
func anOlderAnswerDoesNotReplaceTheTwinThatWasFound(given: String) async throws {
    let names = ["b.jpg", "c.jpg", "d.jpg", "e.jpg"]
    let files = SwappingFiles(Dictionary(uniqueKeysWithValues: zip(names, "bcde")))
    let (hasAnswer, mayAnswer) = (AppTestGate(), AppTestGate())
    defer { [hasAnswer, mayAnswer].forEach { $0.open() } }
    let folder = try await LargeFolder(
        names: names, hasher: files, thumbnailGenerator: files,
        newlyAnnotated: { indexer, itemIDs in
            Task {
                await hasAnswer.wait()
                await indexer.readFingerprints(ofItems: itemIDs)
            }
            // A label or rating returns the photos as they are now. For a keyword, they are read next.
            if given != "keyword" {
                hasAnswer.open()
                mayAnswer.blockUntilOpen()
            }
        })
    defer { folder.remove() }
    try await folder.refresh(.scheduled)
    try await folder.scrollThroughFolder()
    let item = try #require(folder.item(named: "b.jpg"))
    let other = try #require(folder.item(named: "e.jpg"))
    try #require(item.contentFingerprint == nil)
    let pictures = [folder.thumbnail(of: item.id), folder.thumbnail(of: other.id)]
    #expect(pictures[0] != pictures[1])
    files.swap("b.jpg", "e.jpg")

    // Without the other twin, so that the folder is refreshed only once.
    let selected = folder.items.filter { $0.displayName != "e.jpg" }.map(\.id)
    folder.model.selection = MediaSelection(Set(selected), activeID: item.id)
    let change = Task {
        switch given {
        case "label": await folder.model.setSelectedItemLabel(.red)
        case "rating":
            folder.model.rateSelectedPhotos(.stars(.three))
            await folder.model.newestChange?.value
        default:
            folder.probe.afterNextItemsRead {
                hasAnswer.open()
                mayAnswer.blockUntilOpen()
            }
            await folder.model.addKeywords("Rome")
        }
    }
    await waitUntil { folder.item(item.id)?.contentFingerprint?.sha256.first == "e" }
    mayAnswer.open()
    await change.value

    let shown = try #require(folder.item(item.id))
    try #require(shown.contentFingerprint?.sha256.first == "e")
    #expect(shown.isAnnotated)
    #expect(folder.model.selection.itemIDs == Set(selected))
    // The catalog had the two in each other's places, so both pictures were wrong. The cells ask for what
    // is missing.
    try #require(folder.thumbnail(of: item.id) != pictures[0])
    try #require(folder.thumbnail(of: other.id) != pictures[1])
    for item in [shown, other] { folder.model.requestThumbnail(for: item) }
    await waitUntil { [item, other].map { folder.thumbnail(of: $0.id) } == [pictures[1], pictures[0]] }
    // Showing the twin read only the first two photos of the folder again, and this is the third.
    let last = try #require(folder.item(named: "d.jpg"))
    #expect(last.isAnnotated)
    if given == "keyword" {
        #expect(folder.model.folderContents?.loadedItems.needsReading(last.id) == true, "read before the refresh")
    }
}
