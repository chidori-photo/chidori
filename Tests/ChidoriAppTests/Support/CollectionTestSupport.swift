#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Smart collections of the made-up library, whose folders have the IDs 1 to 4.
@MainActor
extension ShuffledBrowser {
    var comparison: CollectionComparison { model.collections.comparison }

    /// Returns once chidori knows whether something is different, or that it can't find out.
    func finishComparing() async { await waitUntil { self.comparison.isUpToDate } }

    @discardableResult
    func create(_ name: String, _ rule: CollectionRule, in folderID: Int64? = nil) async throws -> Int64 {
        let id = try writer.createSmartCollection(
            named: CollectionName(name), rules: RuleTree(rule), inFolder: folderID).id
        await model.readCollections()
        return id
    }

    func label(_ label: ChidoriDomain.Label?, _ ids: [Int64]) throws {
        _ = try writer.setMediaItemColorLabels(ids.map { try item($0) }, label: label)
    }

    /// "Italy" has these photos of all three folders, which have a red label.
    @discardableResult
    func createItaly() async throws -> (id: Int64, photos: [Int64]) {
        let photos = try [ids(in: trip)[3], ids(in: trip)[7], ids(in: day)[1], ids(in: other)[2]]
        try label(.red, photos)
        return (try await create("Italy", .label(.red)), photos)
    }

    func deleteKeyword(_ typed: String, using action: (Int64) async throws -> Void) async throws {
        let choices = try KeywordPath.list(in: typed).map { KeywordChoice.new($0, inside: nil) }
        _ = try environment.photoKeywords.add(choices, to: [try item(ids(in: trip)[0])])
        let id = try #require(try environment.photoKeywords.all().keywords.first).id
        try await action(id)
        _ = try environment.photoKeywords.delete(id)
    }

    /// What VoiceOver reads for each row of the list.
    var rows: [String] { model.collections.nodes.map(\.accessibilityLabel) }

    func requireOpen(_ name: String) throws {
        try #require(model.openContents != nil && model.openName == name)
    }
}
#endif
