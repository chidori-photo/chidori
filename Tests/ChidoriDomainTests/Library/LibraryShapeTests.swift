// The made-up libraries of tests and benchmarks have the shape that LibraryShape says (#1101).
// Otherwise the numbers in docs/benchmarks would be for another library.
import Foundation
import Testing
import ChidoriDomain
import LibraryShape

@Test(arguments: ["", "undated=3 levels=5 names=short copies=0 folders=50000", "levels=2 folders=3900", "folders=12"])
func madeUpFoldersHaveTheirShape(changes: String) throws {
    let shape = try #require(LibraryShape(changing: changes))
    let folders = try LibraryFolders(shape).folders
    #expect(folders.count == shape.folderCount)
    #expect(folders.enumerated().allSatisfy { $1.id == Int64($0) + 1 })
    #expect(Set(folders.map(\.path.canonicalKey)).count == folders.count)
    // Each one is directly inside its parent, which comes before it.
    #expect(folders.dropFirst().allSatisfy { folder in
        guard let parentID = folder.parentID, parentID < folder.id else { return false }
        let parent = folders[Int(parentID) - 1]
        return folder.path.isDirectChild(of: parent.path) && folder.level == parent.level + 1
    })
    #expect(folders.map(\.level).max() == shape.levels.upperBound)
    guard folders.count > 1_000 else { return }
    let share = Double(folders.count { shape.levels.contains($0.level) }) / Double(folders.count)
    #expect(share > 0.85)
}

@Test func madeUpPhotosHaveTheirShape() throws {
    let count = 50_000
    var photos = LibraryPhotos(LibraryShape(), seed: 1)
    let made = (1...count).map { photos.next(number: $0, takenAt: Int64($0)) }
    // 5 standard deviations are 0.9 percent, and a few more for the copies.
    #expect(abs(Double(made.count { $0.captureDate == nil }) / Double(count) - 0.8) < 0.015)
    #expect(abs(1 - Double(Set(made.map(\.contentHash)).count) / Double(count) - 0.1) < 0.01)
    #expect(Set(made.map(\.name)).count == count)
    #expect(abs(Double(made.count { !$0.name.allSatisfy(\.isASCII) }) / Double(count) - 0.2) < 0.01)
    for photo in made.prefix(200) { #expect(try RelativePath(photo.name).canonicalName == photo.name) }
}

@Test(arguments: ["undated", "undated=101", "undated=3-5", "levels=0", "levels=7-6", "names=any", "photos=3", "copies=", "folders=10"])
func aShapeThatNobodyCanMeanIsRefused(text: String) {
    #expect(LibraryShape(changing: text) == nil)
}
