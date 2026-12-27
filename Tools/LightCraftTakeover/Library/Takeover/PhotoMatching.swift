/// What became of a photo of LightCraft. The report counts each of them once.
public enum PhotoResult: String, Encodable, CaseIterable, Sendable {
    /// chidori has it at the same path.
    case found
    /// It isn't at its path, but there is exactly one photo elsewhere that it can be.
    case moved
    /// Everything that it has was decided by an earlier run.
    case takenBefore

    // Nothing is taken in these cases.
    /// chidori hasn't indexed its folder completely. A later run finds it.
    case notIndexed
    /// chidori knows its folder, and it isn't there.
    case gone
    case otherSize
    case otherPixels
    /// Several missing photos in chidori had this path and fit.
    case severalMissing
    /// There are photos elsewhere that it can be, but more than one, or one that can also be another
    /// photo of LightCraft.
    case ambiguous
    /// It, or a folder above it, has a second name that differs only by case or by how accents are stored.
    case secondSpelling
    /// LightCraft doesn't know how large the file is.
    case unknownSize
    /// Not below any of the mount points.
    case otherVolume
    case outsideRoot
    /// A picture that LightCraft draws itself, or a path that no file can have.
    case noPath
    /// An earlier run knew another file under its number.
    case otherFileBefore
}
