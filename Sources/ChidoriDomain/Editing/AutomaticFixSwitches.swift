/// Which automatic fixes are on for a photo.
///
/// Auto Levels excludes Auto White Balance and Auto Contrast, because it does a part
/// of what each of them does: it reduces a color cast and stretches the range from
/// black to white. Turning it on turns those two off, and turning on one of them turns
/// it off. The order of clicks isn't stored, because the fixes always run in the same
/// order.
public struct AutomaticFixSwitches: Hashable, Sendable {
    /// Has no case for a combination that isn't allowed.
    private enum Tones: Hashable {
        case levels
        case separate(whiteBalance: Bool, contrast: Bool)
    }

    private var tones: Tones
    public var colors: Bool

    public init(whiteBalance: Bool = false, contrast: Bool = false, colors: Bool = false) {
        tones = .separate(whiteBalance: whiteBalance, contrast: contrast)
        self.colors = colors
    }

    public init(levels: Bool, colors: Bool = false) {
        tones = levels ? .levels : .separate(whiteBalance: false, contrast: false)
        self.colors = colors
    }

    /// Red, green and blue each stretched on their own, which also reduces a color cast.
    public var levels: Bool {
        get { tones == .levels }
        set {
            if newValue != levels {
                tones = newValue ? .levels : .separate(whiteBalance: false, contrast: false)
            }
        }
    }

    public var whiteBalance: Bool {
        get { tones == .separate(whiteBalance: true, contrast: contrast) }
        set {
            // Turning off what is off already must not turn off Auto Levels.
            if newValue != whiteBalance {
                tones = .separate(whiteBalance: newValue, contrast: contrast)
            }
        }
    }

    /// Red, green and blue stretched in the same way, so that the colors keep their balance.
    public var contrast: Bool {
        get {
            if case .separate(_, let contrast) = tones { contrast } else { false }
        }
        set {
            if newValue != contrast {
                tones = .separate(whiteBalance: whiteBalance, contrast: newValue)
            }
        }
    }
}
