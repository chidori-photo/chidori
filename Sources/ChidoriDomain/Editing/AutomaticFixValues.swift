/// What the automatic fixes do to one photo, as plain numbers.
///
/// Save these numbers, not only the switches: a later version of chidori may work
/// out others, and the photo must keep its look. The same numbers always give the
/// same picture, because applying them uses only basic arithmetic. That holds as
/// long as the formulas in this file stay the same. To change one, keep the old one
/// for photos that were fixed with it.
///
/// Each type here refuses numbers that no picture can be made with, such as NaN
/// ("not a number"), so damaged saved values can't be loaded. That check is wider
/// than `AutomaticFixLimits` on purpose: tighter limits must not make older values
/// unreadable.
///
/// A property is nil if its fix is off. A fix that is on but found nothing to do has
/// values that change nothing, so that the switches can be read from the values.
public struct AutomaticFixValues: Hashable, Sendable {
    public var whiteBalance: WhiteBalance?
    public var stretch: ToneStretch?
    public var colors: ColorBoost?

    public init(
        whiteBalance: WhiteBalance? = nil,
        stretch: ToneStretch? = nil,
        colors: ColorBoost? = nil
    ) {
        self.whiteBalance = whiteBalance
        self.stretch = stretch
        self.colors = colors
    }

    /// Whether applying these values gives the same picture.
    public var changesNothing: Bool {
        (whiteBalance ?? .neutral) == .neutral
            && (stretch.map { $0 == .levels(.full, .full, .full) || $0 == .contrast(.full) } ?? true)
            && (colors ?? .unchanged) == .unchanged
    }

    /// What white balance and the stretch make of each of the 256 values that a byte
    /// can have, for red, green and blue. Looking a result up is much faster than
    /// calculating it for every pixel. Colors come afterwards, with `ColorBoost`.
    public func toneCurves() -> ToneCurves {
        let balance = whiteBalance ?? .neutral
        let ranges: (red: ToneRange, green: ToneRange, blue: ToneRange) = switch stretch {
        case .levels(let red, let green, let blue): (red, green, blue)
        case .contrast(let range): (range, range, range)
        case nil: (.full, .full, .full)
        }
        func curve(_ factor: Double, _ range: ToneRange) -> [Float] {
            (0...255).map { byte in
                Float(range.stretched(WhiteBalance.balanced(Double(byte) / 255, by: factor)))
            }
        }
        return ToneCurves(
            red: curve(balance.red, ranges.red),
            green: curve(balance.green, ranges.green),
            blue: curve(balance.blue, ranges.blue)
        )
    }
}

/// The results of `AutomaticFixValues.toneCurves()`: 256 numbers from 0 to 1 for
/// each color. They never fall from one to the next, so light and dark keep their order.
public struct ToneCurves: Equatable, Sendable {
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]

    init(red: [Float], green: [Float], blue: [Float]) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Auto White Balance: a factor for each color. Above 1 there is more of it, below 1 less.
public struct WhiteBalance: Hashable, Sendable {
    /// Factors that change nothing.
    public static let neutral = WhiteBalance(unchecked: 1, 1, 1)
    private static let valid = 0.1...10.0

    public let red: Double
    public let green: Double
    public let blue: Double

    /// Returns nil unless all factors are from 0.1 to 10. NaN isn't in any range.
    public init?(red: Double, green: Double, blue: Double) {
        guard [red, green, blue].allSatisfy(Self.valid.contains) else {
            return nil
        }
        self.init(unchecked: red, green, blue)
    }

    /// For factors that are known to be valid.
    init(unchecked red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Changes one color of a pixel, from 0 to 1.
    ///
    /// Simply multiplying would tint everything that is white, such as clouds and
    /// lamps, or cut it off. This does the same in dark parts, less and less in lighter
    /// ones, and leaves black and white alone. The price is that light grays keep some
    /// of their cast.
    static func balanced(_ value: Double, by factor: Double) -> Double {
        factor * value / (1 + (factor - 1) * value)
    }

    /// The factor with which `balanced` turns `value` into `target`. Both must be
    /// between 0 and 1, and neither of the two.
    static func factor(from value: Double, to target: Double) -> Double {
        target * (1 - value) / (value * (1 - target))
    }
}

/// Auto Levels or Auto Contrast: which tones become black and white.
public enum ToneStretch: Hashable, Sendable {
    /// Red, green and blue, in this order.
    case levels(ToneRange, ToneRange, ToneRange)
    case contrast(ToneRange)
}

/// The tones from the one that becomes black to the one that becomes white.
public struct ToneRange: Hashable, Sendable {
    /// The range that changes nothing.
    public static let full = ToneRange(unchecked: 0, 1)
    /// Anything narrower would leave little more than black and white.
    private static let smallestWidth = 0.1

    public let black: Double
    public let white: Double

    /// Returns nil unless both are from 0 to 1, with white at least 0.1 above black.
    public init?(black: Double, white: Double) {
        guard black >= 0, white <= 1, white - black >= Self.smallestWidth else {
            return nil
        }
        self.init(unchecked: black, white)
    }

    /// For ranges that are known to be valid.
    init(unchecked black: Double, _ white: Double) {
        self.black = black
        self.white = white
    }

    func stretched(_ value: Double) -> Double {
        min(max((value - black) / (white - black), 0), 1)
    }
}

/// Auto Colors: how much stronger colors get.
public struct ColorBoost: Hashable, Sendable {
    /// The boost that changes nothing. Not called `none`, because with an optional
    /// boost Swift would read that as nil.
    public static let unchanged = ColorBoost(unchecked: 0)

    /// From 0 to 1. With 0.2, a pale color gets 20% stronger.
    public let amount: Double

    /// Returns nil unless the amount is from 0 to 1.
    public init?(amount: Double) {
        guard (0...1).contains(amount) else {
            return nil
        }
        self.init(unchecked: amount)
    }

    /// For amounts that are known to be valid.
    init(unchecked amount: Double) {
        self.amount = amount
    }

    /// Moves red, green and blue away from the gray of the same brightness. The
    /// stronger a color already is, the less it moves, so it isn't cut off.
    ///
    /// `@inlinable` lets the compiler copy this into the loop over all pixels, which
    /// is in another module. Without it, that would be a call for every pixel.
    @inlinable
    public static func boosted(_ color: SIMD3<Float>, by amount: Float) -> SIMD3<Float> {
        let gray = brightness(of: color)
        let strength = color.max() - color.min()
        let factor = 1 + amount * (1 - strength)
        return (gray + (color - gray) * factor).clamped(lowerBound: .zero, upperBound: .one)
    }

    /// How bright a color in Display P3 looks. Green counts most, because the eye is
    /// most sensitive to it. The three shares add up to 1, so a gray gives itself.
    @inlinable
    public static func brightness(of color: SIMD3<Float>) -> Float {
        color.x * 0.229 + color.y * 0.6917 + color.z * 0.0793
    }
}
