// Covers the connection check in features/indexing/nas-outages.feature.
import Testing
import ChidoriDomain

@Test func theNewestFileIsUsedUnlessItsFolderIsInDoubt() throws {
    func file(_ path: String) throws -> RelativePath { try RelativePath(path) }
    var files = ReadFiles()
    #expect(files.file { _ in false } == nil)
    for path in ["L/A/1.jpg", "L/B/1.jpg", "L/B/2.jpg", "L/b/3.jpg"] {
        files.add(try file(path))
    }
    let folder = try file("L/B")

    #expect(files.file { _ in false }?.displayPath == "L/b/3.jpg")
    #expect(files.file { $0.isInside(folder) }?.displayPath == "L/A/1.jpg")
    #expect(files.file { _ in true } == nil)
}
