// Covers files that change around their reading in
// features/indexing/quick-content-hash.feature, for the fake and the real hasher.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

/// One version of a file, with the character that all its bytes are.
private struct FileVersion: Sendable {
    var size: Int64 = 100
    var modifiedAt: Int64 = 5_000
    var content: Character = "a"
}

/// A hasher with a file that a test can change, also while it is being read.
private protocol HashedFile {
    var hasher: any ContentHasher { get }
    var path: String { get }
    var folderPath: String { get }
    func write(_ version: FileVersion) throws
    /// Writes this version once the file was read, before the hasher looks at
    /// the file again.
    func writeAfterReading(_ version: FileVersion?)
}

private struct FakeFile: HashedFile {
    private static let name = "Library/a.jpg"
    private let nas = FakeNAS()
    var hasher: any ContentHasher { nas }
    let path = absolute(Self.name)
    let folderPath = absolute("Library")

    func write(_ version: FileVersion) {
        nas.addFile(Self.name, size: version.size, modified: version.modifiedAt, content: version.content)
    }

    func writeAfterReading(_ version: FileVersion?) {
        nas.setAfterReading { _ in
            if let version { write(version) }
        }
    }
}

private final class RealFile: HashedFile, @unchecked Sendable {
    private let directory: URL
    private var next: FileVersion?
    var path: String { directory.appendingPathComponent("a.jpg").path }
    var folderPath: String { directory.path }
    var hasher: any ContentHasher {
        FileContentHasher(afterReading: { [self] in
            if let next { try write(next) }
        })
    }

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-hasher-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes into the same file, so that the hasher's open one changes too.
    func write(_ version: FileVersion) throws {
        let bytes = Data(repeating: version.content.asciiValue!, count: Int(version.size))
        try bytes.write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: Double(version.modifiedAt) / 1_000)],
            ofItemAtPath: path
        )
    }

    func writeAfterReading(_ version: FileVersion?) {
        next = version
    }
}

enum HasherKind: CaseIterable, Sendable {
    case fake, real

    fileprivate func makeFile() throws -> any HashedFile {
        switch self {
        case .fake: FakeFile()
        case .real: try RealFile()
        }
    }
}

private extension HashedFile {
    /// Always asks for the file with 100 bytes from second 5.
    func read() throws -> ContentFingerprint {
        try hasher.quickFingerprint(atPath: path, size: 100, modifiedAt: 5_000)
    }
}

@Test(arguments: HasherKind.allCases)
func hasherTellsContentsApart(kind: HasherKind) throws {
    let file = try kind.makeFile()
    try file.write(FileVersion())
    let first = try file.read()
    #expect(first.fileSize == 100)
    #expect(try file.read() == first)
    try file.write(FileVersion(content: "b"))
    #expect(try file.read() != first)
}

@Test(arguments: HasherKind.allCases)
func hasherFailsWithoutARegularFile(kind: HasherKind) throws {
    let file = try kind.makeFile()
    #expect(throws: ContentHashingError.notFound) { try file.read() }
    #expect(throws: ContentHashingError.notRegularFile) {
        try file.hasher.quickFingerprint(atPath: file.folderPath, size: 0, modifiedAt: 0)
    }
}

/// Another size or time, with the expected one of the other.
private let otherVersions = [
    FileVersion(size: 99), FileVersion(size: 101),
    FileVersion(modifiedAt: 4_999), FileVersion(modifiedAt: 6_000),
]

@Test(arguments: HasherKind.allCases, 0..<4)
func hasherRefusesAFileThatWasReplacedBeforeReading(kind: HasherKind, index: Int) throws {
    let file = try kind.makeFile()
    try file.write(otherVersions[index])
    #expect(throws: ContentHashingError.fileChanged) { try file.read() }
    // As when a copy gets its final size or time only at the end.
    file.writeAfterReading(FileVersion())
    #expect(throws: ContentHashingError.fileChanged) { try file.read() }
}

@Test(arguments: HasherKind.allCases, 0..<4)
func hasherRefusesAFileThatChangesDuringReading(kind: HasherKind, index: Int) throws {
    let file = try kind.makeFile()
    try file.write(FileVersion())
    file.writeAfterReading(otherVersions[index])
    #expect(throws: ContentHashingError.fileChanged) { try file.read() }
}

@Test(arguments: HasherKind.allCases)
func hasherComparesTheListingToTheSecondButItsOwnTwoLooksExactly(kind: HasherKind) throws {
    let file = try kind.makeFile()
    try file.write(FileVersion(modifiedAt: 5_400))
    #expect(try file.read().fileSize == 100)
    file.writeAfterReading(FileVersion(modifiedAt: 5_900))
    #expect(throws: ContentHashingError.fileChanged) { try file.read() }
}
