/// Which automatic fixes are on for a photo.
///
/// Auto Levels and Auto Contrast share one property, so they can't both be on:
/// both stretch the same range, and the second would do next to nothing. The
/// order of clicks isn't stored, because the fixes always run in the same order.
public struct AutomaticFixSwitches: Hashable, Sendable {
    /// The two ways of stretching a photo to the range from black to white.
    public enum Stretch: Hashable, Sendable, CaseIterable {
        /// Red, green and blue each on their own, which also reduces a color cast. With
        /// white balance on, that is done already, and this does the same as `contrast`.
        case levels
        /// All three in the same way, so that the colors keep their balance.
        case contrast
    }

    public var whiteBalance: Bool
    /// nil if neither Auto Levels nor Auto Contrast is on.
    public var stretch: Stretch?
    public var colors: Bool

    public init(whiteBalance: Bool = false, stretch: Stretch? = nil, colors: Bool = false) {
        self.whiteBalance = whiteBalance
        self.stretch = stretch
        self.colors = colors
    }
}
