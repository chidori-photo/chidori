/// How far the automatic fixes may go. Change them here only.
///
/// They are first guesses, checked with synthetic pictures. The maintainer sets them
/// with real photos before the release (#270). Photos that were fixed before keep
/// their saved values, so a change here never alters them.
///
/// Brightness and color are numbers from 0 to 1 as they are stored in a photo, not
/// amounts of light: 0.5 looks about half as bright as white.
public enum AutomaticFixLimits {
    /// The share of pixels at each end that a stretch ignores, so that a lamp or a
    /// speck of dust doesn't decide for the whole photo.
    public static let ignoredShare = 0.005
    /// The brightest tone that may become black. Fog has nothing darker than a
    /// medium gray, and must not get real black.
    public static let highestBlackPoint = 0.1
    /// The darkest tone that may become white. Keeps an evening from turning into
    /// day. Together with the black point, contrast grows by a third at most.
    public static let lowestWhitePoint = 0.85
    /// How far apart Auto Levels may set the black points of red, green and blue, and
    /// their white points. More would remove stronger casts, but also turn a sunset
    /// yellow, and gray text pink because of one blue button.
    public static let largestLevelsDifference = 0.03
    /// A photo in which no color covers more than this is of one color, almost black
    /// or almost white. It says nothing about light or contrast, and stretching it
    /// would only bring out noise, so it stays as it is.
    public static let smallestRange = 0.05

    /// Auto White Balance looks at midtones only: dark parts are noisy, and in bright
    /// ones a color may already be cut off at white. Never include 0 or 1: black and
    /// white have no tint to calculate with.
    public static let midtones = 0.2...0.8
    /// The most color a pixel may have to count as something gray under colored light:
    /// the difference between its strongest and weakest color, as a share of the
    /// strongest. It is higher than `trustedNeutralSaturation`, so that a gray road
    /// in orange light isn't outvoted by the few gray pixels of the sky above it.
    public static let highestNeutralSaturation = 0.3
    /// Up to this much color, a tint is taken for a cast and removed. Above, it is more
    /// and more likely the color of the thing itself, such as leaves, haze or a
    /// pale sky, and less and less of it is removed: with twice as much color, a quarter.
    public static let trustedNeutralSaturation = 0.1
    /// The share of such pixels with about the same tint that Auto White Balance needs.
    /// With fewer, a single small thing would decide, which may not be gray at all.
    public static let smallestNeutralShare = 0.05
    /// The strongest white balance factor; its reciprocal is the weakest. It moves a
    /// medium gray by 0.06 at most, so the light of a lamp stays a little warm.
    public static let strongestBalance = 1.25

    /// The boost of Auto Colors for a photo without any color. "Subtly" means that
    /// one shouldn't notice it without a comparison.
    public static let strongestColorBoost = 0.25
    /// A photo with this much color on average gets no boost: it is colorful already.
    /// Measured as the difference between a pixel's strongest and weakest color.
    public static let colorfulAverage = 0.4
}
