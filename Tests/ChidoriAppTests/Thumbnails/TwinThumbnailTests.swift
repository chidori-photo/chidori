import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for "Thumbnails of twins that changed places" in
// features/labeling/labels-and-moves.feature.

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
    ) throws -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xE0, content(path).asciiValue ?? 0, 0xFF, 0xD9])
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
        await waitUntil { (try? folder.environment.catalogStore.mediaItems(ids: [item.id]).first?.unreadChange) == .some(nil) }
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
