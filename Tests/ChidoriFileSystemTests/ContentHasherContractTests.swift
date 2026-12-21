import CryptoKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

private struct ContentHasherFixture {
    let path: String
    let expected: Result<ContentFingerprint, ContentHashingError>
}

private struct FakeContentHasher: ContentHasher {
    let outcomes: [String: Result<ContentFingerprint, ContentHashingError>]

    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        try Task.checkCancellation()
        if let outcome = outcomes[path] {
            return try outcome.get()
        }
        throw ContentHashingError.notFound
    }
}

private func assertContentHasherContract(
    _ hasher: any ContentHasher,
    fixtures: [ContentHasherFixture],
    missingPath: String
) async throws {
    for fixture in fixtures {
        switch fixture.expected {
        case .success(let expected):
            let actual = try await hasher.quickFingerprint(atPath: fixture.path)
            #expect(actual == expected)
        case .failure(let expectedError):
            do {
                _ = try await hasher.quickFingerprint(atPath: fixture.path)
                Issue.record("expected \(expectedError) for \(fixture.path)")
            } catch let error as ContentHashingError {
                #expect(error == expectedError)
            } catch {
                Issue.record("unexpected error \(error) for \(fixture.path)")
            }
        }
    }

    do {
        _ = try await hasher.quickFingerprint(atPath: missingPath)
        Issue.record("expected notFound")
    } catch let error as ContentHashingError {
        #expect(error == .notFound)
    } catch {
        Issue.record("unexpected error \(error)")
    }

    let task = Task {
        while !Task.isCancelled {
            await Task.yield()
        }
        return try await hasher.quickFingerprint(atPath: fixtures[0].path)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
}

@Test func contentHasherContractRunsAgainstFakeAndRealAdapter() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-hasher-contract-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let small = directory.appendingPathComponent("small.bin")
    let smallData = Data("abc".utf8)
    try smallData.write(to: small)
    let smallFingerprint = try ContentFingerprint(
        fileSize: 3,
        sha256: SHA256.hash(data: smallData).map { String(format: "%02x", $0) }.joined()
    )

    let empty = directory.appendingPathComponent("empty.bin")
    try Data().write(to: empty)
    let emptyFingerprint = try ContentFingerprint(
        fileSize: 0,
        sha256: SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
    )

    let link = directory.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: small)

    let fixtures = [
        ContentHasherFixture(path: small.path, expected: .success(smallFingerprint)),
        ContentHasherFixture(path: empty.path, expected: .success(emptyFingerprint)),
        ContentHasherFixture(path: directory.path, expected: .failure(.notRegularFile)),
        ContentHasherFixture(path: link.path, expected: .failure(.notRegularFile)),
    ]
    let fake = FakeContentHasher(
        outcomes: Dictionary(uniqueKeysWithValues: fixtures.map { ($0.path, $0.expected) })
    )
    try await assertContentHasherContract(
        fake,
        fixtures: fixtures,
        missingPath: directory.appendingPathComponent("missing.bin").path
    )
    try await assertContentHasherContract(
        FileContentHasher(),
        fixtures: fixtures,
        missingPath: directory.appendingPathComponent("missing.bin").path
    )
}
