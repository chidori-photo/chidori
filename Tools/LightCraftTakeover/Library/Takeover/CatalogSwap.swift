import Foundation

/// Why a run's catalog wasn't put in place, or the one from before wasn't put back. Then everything is
/// where it was.
public enum SwapRefusal: Error, Equatable, Sendable {
    case programsOpen([String])
    /// The folder isn't one of a finished run.
    case notARun
    /// `check.py` hasn't looked at the run yet.
    case notChecked
    case checkFailed
    /// This file isn't the one that was checked.
    case changedSinceTheCheck(String)
    /// Something was written to the catalog since the run made its copy.
    case catalogChanged
    /// The run's catalog is in place already.
    case alreadyInPlace
    /// Nothing of this run was put in place, or the catalog from before is back already.
    case notInPlace
    /// Another run was put in place since. That one has to be taken back first.
    case anotherRunInPlace
}

/// Puts the catalog of a run in the place of chidori's, and takes it back (#470). Not yet.
public struct CatalogSwap {
    public init(catalog: URL, run: URL, openPrograms: @escaping () -> [String]) {}
    public func putInPlace() throws -> URL { throw SwapRefusal.notARun }
    public func goBack() throws -> URL { throw SwapRefusal.notARun }
}
