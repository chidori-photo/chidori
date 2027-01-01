import ChidoriDomain

/// Finding out which folders that are gone only got another name outside chidori, and giving it to them, so that
/// everything in them stays as it is and nothing has to be read again (issue #643).
extension CatalogIndexer {
    /// Finds out which of these folders, which are gone, have another name now, and gives it to them.
    ///
    /// - Parameters:
    ///   - gone: Folders in `parent` that aren't missing in the catalog, and that were confirmed gone (`confirm`).
    ///   - candidates: All new folders in the same listing of `parent`: those that are there in one spelling
    ///     and that the catalog has neither as present nor as missing.
    /// - Returns: The IDs of all folders that have another path now, those inside included. Or nil if an old folder
    ///   is back or a new one is gone by now, so that `parent` has to be listed again.
    func takeNewNames(
        of gone: [Folder], in parent: Folder, among candidates: [ListedEntry],
        connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> Set<Int64>? {
        // Only until the tests have failed without the rule.
        []
    }
}
