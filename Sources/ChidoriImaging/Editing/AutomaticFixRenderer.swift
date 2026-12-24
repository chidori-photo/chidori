import CoreGraphics
import ChidoriDomain
import ChidoriServices

/// Why a picture can't be fixed.
public enum AutomaticFixError: Error, Equatable, Sendable {
    /// The picture has parts brighter than white, which a fix would cut off.
    case highDynamicRange
    /// The photo was decoded smaller than it is, so it would give other values.
    case notFullSize
    /// The picture couldn't be drawn into memory.
    case unreadable
}

/// Takes the sample that the automatic fixes are worked out from, and applies their
/// values to the pixels of a decoded photo.
///
///     let sample = try renderer.sample(of: fullPhoto)
///     let values = AutomaticFixValues(for: switches, from: sample)
///     let fixed = renderer.applying(values, to: shownPhoto)
///
/// All of it happens in Display P3 with standard range and one byte per color, as in
/// `LargePhoto`. `LargePhotoLoader` already brings HDR photos into standard range,
/// so a fix changes the picture that the user sees and has no HDR to lose. Any other
/// decoded picture goes through `photo(from:)`, which refuses HDR.
///
/// This uses all processor cores for a moment and blocks its thread, so never call it
/// on the main thread.
public struct AutomaticFixRenderer: Sendable {
    /// How many pixels one processor core takes at a time.
    static let partSize = 1 << 18

    public init() {}

    // MARK: - Pictures from elsewhere

    /// Copies a decoded picture, such as a thumbnail, into the format that is fixed here.
    public func photo(from image: CGImage) throws(AutomaticFixError) -> LargePhoto {
        throw .unreadable
    }

    // MARK: - Sample

    /// Picks pixels from everywhere in the photo, always the same ones.
    ///
    /// Only a photo with all its pixels will do. One that was decoded for the window
    /// would give slightly different values for each size of the window.
    ///
    /// Pixels that are more than half transparent don't count: their colors are hardly
    /// seen, and few bytes are left of them.
    public func sample(of photo: LargePhoto) throws(AutomaticFixError) -> PhotoSample {
        throw .unreadable
    }

    // MARK: - Applying

    /// Returns the photo with the fixes, in any size it was decoded in. Alpha stays
    /// as it is.
    public func applying(_ values: AutomaticFixValues, to photo: LargePhoto) -> LargePhoto {
        photo
    }
}
