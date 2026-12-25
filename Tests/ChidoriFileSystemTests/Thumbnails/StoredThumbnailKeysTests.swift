// Covers features/thumbnails/thumbnail-cache-recovery.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem

struct StoredThumbnailKeysTests {
    private let files = FileManager.default
    private let future = Date(timeIntervalSinceNow: 1_000_000)

    /// A cache in a folder of its own, with room beside it for files that aren't chidori's.
    private func withCache(_ body: (URL, URL) throws -> Void) throws {
        let folder = files.temporaryDirectory
            .appendingPathComponent("chidori-stored-keys-\(UUID().uuidString)", isDirectory: true)
        let cache = folder.appendingPathComponent("cache", isDirectory: true)
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        try body(cache, folder)
    }

    private func key(_ start: String) throws -> ThumbnailKey {
        try ThumbnailKey(hex: start + String(repeating: "0", count: 64 - start.count))
    }

    private func save(_ path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func keys(in cache: URL, savedBefore date: Date) throws -> Set<ThumbnailKey> {
        var found: [ThumbnailKey] = []
        try LocalThumbnailFileStore(rootURL: cache).forEachFolderOfKeys(savedBefore: date) { keys, _ in
            found += keys
        }
        #expect(Set(found).count == found.count)
        return Set(found)
    }

    @Test func everyThumbnailIsFound() throws {
        try withCache { cache, _ in
            let saved = try ["0000", "00ff", "ab12", "ab1201", "ffff"].map(key)
            for key in saved {
                try save(key.relativePath, in: cache)
            }
            #expect(try keys(in: cache, savedBefore: future) == Set(saved))
        }
    }

    @Test func aCacheWithoutThumbnailsHasNoKeys() throws {
        try withCache { cache, _ in
            let found = try keys(in: cache, savedBefore: future)
            #expect(found.isEmpty)
        }
    }

    @Test func newerThumbnailsAreLeftOut() throws {
        try withCache { cache, _ in
            let old = try key("ab12"), new = try key("ab13")
            for key in [old, new] {
                try save(key.relativePath, in: cache)
            }
            try files.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_000)],
                ofItemAtPath: cache.appendingPathComponent(old.relativePath).path
            )
            #expect(try keys(in: cache, savedBefore: Date(timeIntervalSince1970: 2_000)) == [old])
        }
    }

    @Test func foreignFilesAreLeftOut() throws {
        try withCache { cache, _ in
            let name = try key("ab12").hex
            for path in [
                "thumbs/notes.txt", "thumbs/ab/notes.jpg", "thumbs/ab/12/notes.jpg",
                "thumbs/ab/12/\(name).png", "thumbs/ab/12/\(name)", "thumbs/ab/12/x\(name).jpg",
                // The right name in the wrong place.
                "\(name).jpg", "thumbs/\(name).jpg", "thumbs/ab/\(name).jpg", "thumbs/ab/13/\(name).jpg",
                "thumbs/ab/12/more/\(name).jpg", "other/ab/12/\(name).jpg",
            ] {
                try save(path, in: cache)
            }
            // A folder with the name of a thumbnail.
            try save("thumbs/cd/12/\(try key("cd12").hex).jpg/inside.txt", in: cache)
            #expect(try keys(in: cache, savedBefore: future).isEmpty)
        }
    }

    /// Following one could delete files outside the cache.
    @Test(arguments: ["thumbs", "thumbs/ab", "thumbs/ab/12", "file"])
    func linksAreNotFollowed(_ link: String) throws {
        try withCache { cache, folder in
            let key = try key("ab12")
            let path = link == "file" ? key.relativePath : link
            try save(key.relativePath, in: folder.appendingPathComponent("outside"))
            let url = cache.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(
                at: url, withDestinationURL: folder.appendingPathComponent("outside/\(path)"))
            // The link does lead to the thumbnail.
            #expect(files.fileExists(atPath: cache.appendingPathComponent(key.relativePath).path))
            #expect(try keys(in: cache, savedBefore: future).isEmpty)
        }
    }

    @Test func onlyTheChosenThumbnailIsDeleted() throws {
        try withCache { cache, _ in
            let chosen = try key("ab12"), other = try key("ab1201")
            for key in [chosen, other] {
                try save(key.relativePath, in: cache)
            }
            try LocalThumbnailFileStore(rootURL: cache).forEachFolderOfKeys(savedBefore: future) { _, deleteFile in
                try deleteFile(chosen)
                // Somebody else may have been faster, which is just as good.
                try deleteFile(chosen)
            }
            #expect(try keys(in: cache, savedBefore: future) == [other])
        }
    }

    enum Replacement: CaseIterable {
        case linkToAFolder, linkToAFile, folder, newerThumbnail
    }

    /// Something else can take a thumbnail's place after chidori found it.
    @Test(arguments: Replacement.allCases)
    func whatTakesThePlaceOfAThumbnailIsLeftAlone(_ replacement: Replacement) throws {
        try withCache { cache, folder in
            let key = try key("ab12")
            let file = cache.appendingPathComponent(key.relativePath)
            let outside = folder.appendingPathComponent("outside/\(key.hex).jpg")
            try save(key.relativePath, in: cache)
            try save("outside/\(key.hex).jpg", in: folder)
            try files.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: file.path)

            var calls = 0
            try LocalThumbnailFileStore(rootURL: cache)
                .forEachFolderOfKeys(savedBefore: Date(timeIntervalSince1970: 2_000)) { _, deleteFile in
                    calls += 1
                    switch replacement {
                    case .linkToAFolder:
                        let parent = file.deletingLastPathComponent()
                        try files.moveItem(at: parent, to: folder.appendingPathComponent("moved"))
                        try files.createSymbolicLink(
                            at: parent, withDestinationURL: outside.deletingLastPathComponent())
                    case .linkToAFile:
                        try files.removeItem(at: file)
                        try files.createSymbolicLink(at: file, withDestinationURL: outside)
                    case .folder:
                        try files.removeItem(at: file)
                        try save("\(key.relativePath)/inside.txt", in: cache)
                    case .newerThumbnail:
                        try files.removeItem(at: file)
                        try save(key.relativePath, in: cache)
                    }
                    try deleteFile(key)
                }

            #expect(calls == 1)
            #expect(files.fileExists(atPath: outside.path))
            #expect(files.fileExists(atPath: file.path))
            if replacement == .folder {
                #expect(files.fileExists(atPath: file.appendingPathComponent("inside.txt").path))
            }
        }
    }

    /// Otherwise the cleanup would count as done.
    @Test func aFolderThatCannotBeReadIsAnError() throws {
        try withCache { cache, _ in
            let key = try key("ab12")
            try save(key.relativePath, in: cache)
            let blocked = cache.appendingPathComponent("thumbs/ab").path
            chmod(blocked, 0)
            defer { chmod(blocked, 0o700) }
            #expect(throws: (any Error).self) { try keys(in: cache, savedBefore: future) }
        }
    }
}
