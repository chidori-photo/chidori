/// Why a folder couldn't be read although the NAS was connected
/// (decision 0017 / domain invariant D19).
///
/// The failure is stored next to the folder's index state, because a folder can
/// fail whether or not it was indexed before. The names are stored in the
/// catalog, so changing one needs a migration.
public enum FolderFailure: String, CaseIterable, Hashable, Sendable {
    /// The NAS refused access.
    case permissionDenied
    /// The folder is damaged, isn't there, or can't be used for another reason.
    case unreadable
    /// The NAS was connected but didn't answer within the time limit.
    case timedOut
}
