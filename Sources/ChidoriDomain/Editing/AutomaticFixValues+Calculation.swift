extension AutomaticFixValues {
    /// Works out the values of the fixes that are on: first white balance, then
    /// levels or contrast, then colors. Each one looks at the original as the ones
    /// before it changed it.
    public init(for switches: AutomaticFixSwitches, from sample: PhotoSample) {
        let ranges = sample.channelRanges()
        let isFlat = ranges.allSatisfy { $0.white - $0.black < AutomaticFixLimits.smallestRange }

        var values = AutomaticFixValues()
        if switches.whiteBalance {
            values.whiteBalance = isFlat ? .neutral : WhiteBalance(from: sample)
        }
        if let stretch = switches.stretch {
            values.stretch = ToneStretch(
                stretch,
                ranges: isFlat ? [.full, .full, .full] : ranges,
                after: values.whiteBalance
            )
        }
        if switches.colors {
            values.colors = isFlat ? ColorBoost.unchanged : ColorBoost(from: sample, after: values.toneCurves())
        }
        self = values
    }
}

/// The darkest and lightest tone of one color, from 0 to 1. Unlike a `ToneRange`,
/// they may be equal.
private struct ChannelRange {
    static let full = ChannelRange(black: 0, white: 1)

    var black: Double
    var white: Double
}

extension PhotoSample {
    /// The ranges of red, green and blue without the ignored share at both ends, or
    /// none for an empty sample.
    fileprivate func channelRanges() -> [ChannelRange] {
        guard !pixels.isEmpty else {
            return []
        }
        // How many pixels have each of the 256 values, for each color.
        var counts = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
        for pixel in pixels {
            for channel in 0..<3 {
                counts[channel][Int(pixel[channel])] += 1
            }
        }
        let ignored = Int(Double(pixels.count) * AutomaticFixLimits.ignoredShare)
        /// The first value after the ignored pixels, going through `values` in order.
        func end(_ counts: [Int], _ values: some Sequence<Int>) -> Double {
            var passed = 0
            for value in values {
                passed += counts[value]
                if passed > ignored {
                    return Double(value) / 255
                }
            }
            return 0
        }
        return counts.map { counts in
            ChannelRange(black: end(counts, 0...255), white: end(counts, (0...255).reversed()))
        }
    }
}

extension WhiteBalance {
    /// Assumes that the most common tint among midtones with little color is gray in
    /// reality, and makes it gray, or a little less colorful if that is doubtful.
    ///
    /// Gray things under the same light share one tint, however bright they are. An
    /// average of all such midtones would also count a pale sky, and turn the gray
    /// road below it brown.
    fileprivate init(from sample: PhotoSample) {
        // A map of tints: the share of red goes across, the share of blue down, both
        // in percent. Green is the rest. Each cell adds up the pixels of its tint.
        let side = 101
        var sums = [SIMD3<Double>](repeating: .zero, count: side * side)
        var counts = [Int](repeating: 0, count: side * side)
        for pixel in sample.pixels {
            let color = SIMD3<Float>(pixel) / 255
            let strongest = color.max()
            guard AutomaticFixLimits.midtones.contains(Double(ColorBoost.brightness(of: color))),
                  Double(strongest - color.min())
                    <= Double(strongest) * AutomaticFixLimits.highestNeutralSaturation else {
                continue
            }
            let total = Int(pixel.x) + Int(pixel.y) + Int(pixel.z)
            let cell = 100 * Int(pixel.z) / total * side + 100 * Int(pixel.x) / total
            sums[cell] += SIMD3<Double>(color)
            counts[cell] += 1
        }
        // A cell counts together with those around it, because noise spreads a tint.
        // So little color is never at the edge of the map.
        var sum = SIMD3<Double>.zero
        var count = 0
        for center in counts.indices where counts[center] > 0 {
            let around = [center - side, center, center + side].flatMap { [$0 - 1, $0, $0 + 1] }
            let found = around.reduce(0) { $0 + counts[$1] }
            if found > count {
                count = found
                sum = around.reduce(.zero) { $0 + sums[$1] }
            }
        }
        guard count > 0,
              Double(count) >= Double(sample.pixels.count) * AutomaticFixLimits.smallestNeutralShare else {
            self = .neutral
            return
        }
        // The midtones and their little color keep the average away from 0 and 1,
        // where no factor would exist.
        let average = sum / Double(count)
        let gray = Double(ColorBoost.brightness(of: SIMD3<Float>(average)))
        // Nothing tells olive leaves from gray ones in green light. So the more color
        // the tint has, the less it changes.
        let saturation = (average.max() - average.min()) / average.max()
        let doubt = max(1, saturation / AutomaticFixLimits.trustedNeutralSaturation)
        func factor(_ value: Double) -> Double {
            let strongest = AutomaticFixLimits.strongestBalance
            let full = min(max(Self.factor(from: value, to: gray), 1 / strongest), strongest)
            return 1 + (full - 1) / (doubt * doubt)
        }
        self.init(unchecked: factor(average.x), factor(average.y), factor(average.z))
    }
}

extension ToneStretch {
    /// White balance never changes the order of tones, so the ends of a range stay its
    /// ends and nothing has to be counted again.
    ///
    /// `balance` is nil if Auto White Balance is off. If it is on, Auto Levels leaves
    /// the colors alone and stretches like Auto Contrast. White balance keeps white as
    /// it is, so light grays still have some of their cast. Levels would remove that as
    /// well, and give everything darker the opposite cast: brown shadows on snow.
    fileprivate init(
        _ stretch: AutomaticFixSwitches.Stretch,
        ranges: [ChannelRange],
        after balance: WhiteBalance?
    ) {
        let factors = [balance?.red ?? 1, balance?.green ?? 1, balance?.blue ?? 1]
        let balanced = zip(ranges, factors).map { range, factor in
            ChannelRange(
                black: WhiteBalance.balanced(range.black, by: factor),
                white: WhiteBalance.balanced(range.white, by: factor)
            )
        }
        // From the darkest to the lightest of all three colors, so that a strong red
        // isn't cut off because the photo is dark otherwise.
        let whole = ToneRange(limiting: ChannelRange(
            black: min(balanced[0].black, balanced[1].black, balanced[2].black),
            white: max(balanced[0].white, balanced[1].white, balanced[2].white)
        ))
        switch stretch {
        case .levels where balance != nil:
            self = .levels(whole, whole, whole)
        case .levels:
            self = .levels(
                ToneRange(limiting: balanced[0]),
                ToneRange(limiting: balanced[1]),
                ToneRange(limiting: balanced[2])
            )
        case .contrast:
            self = .contrast(whole)
        }
    }
}

extension ToneRange {
    fileprivate init(limiting range: ChannelRange) {
        self.init(
            unchecked: min(range.black, AutomaticFixLimits.highestBlackPoint),
            max(range.white, AutomaticFixLimits.lowestWhitePoint)
        )
    }
}

extension ColorBoost {
    /// The less color the photo has on average, the stronger the boost.
    fileprivate init(from sample: PhotoSample, after curves: ToneCurves) {
        var sum = 0.0
        for pixel in sample.pixels {
            let color = SIMD3(
                curves.red[Int(pixel.x)], curves.green[Int(pixel.y)], curves.blue[Int(pixel.z)]
            )
            sum += Double(color.max() - color.min())
        }
        let average = sum / Double(sample.pixels.count)
        self.init(
            unchecked: AutomaticFixLimits.strongestColorBoost
                * max(0, 1 - average / AutomaticFixLimits.colorfulAverage)
        )
    }
}
