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
        if switches.levels {
            values.stretch = isFlat ? .levels(.full, .full, .full) : .levels(ranges)
        } else if switches.contrast {
            values.stretch = .contrast(isFlat ? .full : ToneRange(ranges, after: values.whiteBalance ?? .neutral))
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
    /// Stretches each color on its own, but to almost the same range as the others.
    /// All light parts of a sunset are orange. That is no cast, and must stay.
    fileprivate static func levels(_ ranges: [ChannelRange]) -> ToneStretch {
        let difference = AutomaticFixLimits.largestLevelsDifference
        let highestBlack = min(ranges[0].black, ranges[1].black, ranges[2].black) + difference
        let lowestWhite = max(ranges[0].white, ranges[1].white, ranges[2].white) - difference
        func limited(_ range: ChannelRange) -> ToneRange {
            ToneRange(limiting: ChannelRange(
                black: min(range.black, highestBlack), white: max(range.white, lowestWhite)
            ))
        }
        return .levels(limited(ranges[0]), limited(ranges[1]), limited(ranges[2]))
    }
}

extension ToneRange {
    /// One range for all three colors, from the darkest to the lightest of them, so
    /// that a strong red isn't cut off because the photo is dark otherwise.
    ///
    /// White balance never changes the order of tones, so the ends of a range stay its
    /// ends and nothing has to be counted again.
    fileprivate init(_ ranges: [ChannelRange], after balance: WhiteBalance) {
        let balanced = zip(ranges, [balance.red, balance.green, balance.blue]).map { range, factor in
            ChannelRange(
                black: WhiteBalance.balanced(range.black, by: factor),
                white: WhiteBalance.balanced(range.white, by: factor)
            )
        }
        self.init(limiting: ChannelRange(
            black: min(balanced[0].black, balanced[1].black, balanced[2].black),
            white: max(balanced[0].white, balanced[1].white, balanced[2].white)
        ))
    }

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
