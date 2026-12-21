import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

struct AlwaysPresentMediaFileProbe: MediaItemFileProbing {
    func isPresent(atPath path: String) throws -> Bool {
        true
    }
}

@MainActor
final class FakeMediaItemActionPerformer: MediaItemActionPerforming {
    var performed: [ResolvedMediaItemAction] = []
    var error: MediaItemActionError?

    nonisolated init() {}

    func perform(_ target: ResolvedMediaItemAction) async throws {
        performed.append(target)
        if let error {
            throw error
        }
    }
}
