// Covers features/editing/automatic-fixes.feature.
import Testing
@testable import ChidoriDomain

private typealias Pixel = SIMD3<UInt8>

/// A pixel from numbers between 0 and 1.
private func pixel(_ red: Double, _ green: Double, _ blue: Double) -> Pixel {
    func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
    return Pixel(byte(red), byte(green), byte(blue))
}

private func sample(_ pixels: [Pixel]) throws -> PhotoSample {
    try #require(PhotoSample(pixels: pixels))
}

/// `count` pixels that go evenly from `low` to `high`, with a factor for each color.
private func ramp(
    _ low: Double,
    _ high: Double,
    tint: (Double, Double, Double) = (1, 1, 1),
    count: Int = 1000
) -> [Pixel] {
    (0..<count).map { step in
        let gray = low + (high - low) * Double(step) / Double(count - 1)
        return pixel(gray * tint.0, gray * tint.1, gray * tint.2)
    }
}

/// Red, orange and dark violet: warm, and without anything gray.
private let sunset = (0..<1000).map { step in
    let height = Double(step) / 999
    return pixel(0.25 + 0.7 * height, 0.08 + 0.6 * height * height, 0.2 - 0.1 * height)
}

/// Grays from black to white and some strong colors.
private let goodPhoto = ramp(0, 1, count: 900)
    + (0..<300).map { step in
        let light = 0.3 + 0.7 * Double(step) / 299
        return [pixel(light, 0.05, 0.05), pixel(0.05, light, 0.1), pixel(0.05, 0.1, light)][step % 3]
    }

private let everySwitch: [AutomaticFixSwitches] = [false, true].flatMap { colors in
    [
        AutomaticFixSwitches(colors: colors),
        AutomaticFixSwitches(levels: true, colors: colors),
        AutomaticFixSwitches(whiteBalance: true, colors: colors),
        AutomaticFixSwitches(contrast: true, colors: colors),
        AutomaticFixSwitches(whiteBalance: true, contrast: true, colors: colors),
    ]
}
/// As many fixes as can be on together.
private let allFixes = [
    AutomaticFixSwitches(levels: true, colors: true),
    AutomaticFixSwitches(whiteBalance: true, contrast: true, colors: true),
]

/// What becomes of one color.
private func fixed(_ color: Pixel, _ values: AutomaticFixValues) -> SIMD3<Float> {
    let curves = values.toneCurves()
    let toned = SIMD3(curves.red[Int(color.x)], curves.green[Int(color.y)], curves.blue[Int(color.z)])
    return ColorBoost.boosted(toned, by: Float(values.colors?.amount ?? 0))
}

private func spread(_ color: SIMD3<Float>) -> Float { color.max() - color.min() }

private func ranges(_ values: AutomaticFixValues) -> [ToneRange] {
    switch values.stretch {
    case .levels(let red, let green, let blue): [red, green, blue]
    case .contrast(let range): [range]
    case nil: []
    }
}

/// The largest difference that a fix makes to red, green or blue.
private func change(_ color: Pixel, _ values: AutomaticFixValues) -> Float {
    let difference = fixed(color, values) - SIMD3<Float>(color) / 255
    return max(difference.max(), -difference.min())
}

/// A made-up photo with a little noise, and the colors in it that a test looks at.
private struct Scene: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let colors: [Pixel]
    let pixels: [Pixel]

    /// `color` gets a position from 0 to 1, from the left and from the top.
    init(_ name: String, colors: [Pixel], color: (_ x: Double, _ y: Double) -> SIMD3<Double>) {
        testDescription = name
        self.colors = colors
        var generator = SplitMix64(seed: 1)
        func noise() -> Double { Double(Int(generator.next() % 5) - 2) / 255 }
        pixels = (0..<80).flatMap { y in
            (0..<120).map { x in
                let color = color(Double(x) / 119, Double(y) / 79)
                return pixel(color.x + noise(), color.y + noise(), color.z + noise())
            }
        }
    }

    /// Olive leaves next to green ones, above brown ground.
    static let forest = Scene(
        "forest", colors: [pixel(0.42, 0.47, 0.36), pixel(0.25, 0.42, 0.21), pixel(0.22, 0.18, 0.14)]
    ) { x, y in
        guard y < 0.65 else { return SIMD3(0.22, 0.18, 0.14) }
        // Leaves in the sun and in the shade.
        let light = 0.7 + 0.3 * Double(Int(x * 119 + y * 158) % 10) / 9
        return (x < 0.5 ? SIMD3(0.50, 0.55, 0.43) : SIMD3(0.30, 0.50, 0.25)) * light
    }

    /// A pale sky over a dark blue sea, with a white strip between them.
    static let sea = Scene(
        "sea", colors: [pixel(0.60, 0.70, 0.82), pixel(0.67, 0.75, 0.85), pixel(0.10, 0.33, 0.50)]
    ) { _, y in
        switch y {
        case ..<0.47: SIMD3(0.60, 0.70, 0.82) + SIMD3(0.08, 0.06, 0.03) * (y / 0.47)
        case ..<0.5: SIMD3(0.95, 0.96, 0.97)
        default: SIMD3(0.12, 0.38, 0.55) - SIMD3(0.04, 0.10, 0.10) * (y - 0.5) / 0.5
        }
    }

    /// Violet at the top, then peach-colored haze, orange at the horizon and dark ground.
    static let hazySunset = Scene(
        "hazy sunset",
        colors: [pixel(0.49, 0.42, 0.56), pixel(0.86, 0.72, 0.62), pixel(0.95, 0.64, 0.38)]
    ) { _, y in
        let haze = SIMD3(0.86, 0.72, 0.62)
        switch y {
        case ..<0.41: return SIMD3(0.38, 0.33, 0.55) + SIMD3(0.48, 0.39, 0.07) * (y / 0.41)
        case ..<0.75: return haze + SIMD3(0.12, -0.10, -0.32) * (y - 0.41) / 0.34
        default: return SIMD3(0.10, 0.07, 0.08)
        }
    }

    /// An old photo, brown from dark to light.
    static let sepia = Scene(
        "sepia", colors: [pixel(0.32, 0.29, 0.25), pixel(0.53, 0.49, 0.41), pixel(0.75, 0.69, 0.57)]
    ) { x, _ in SIMD3(1.07, 0.98, 0.82) * (0.1 + 0.75 * x) }

    /// White with gray text lines and a small blue button. The colors are gray ones.
    static let screenshot = Scene(
        "screenshot", colors: [pixel(0.2, 0.2, 0.2), pixel(0.5, 0.5, 0.5), pixel(0.93, 0.93, 0.93)]
    ) { x, y in
        if y < 0.1 {
            return x > 0.75 && x < 0.95 ? SIMD3(0, 0.48, 1) : SIMD3(repeating: 0.85)
        }
        return Int(y * 79) % 6 < 2 && x < 0.8 ? SIMD3(repeating: 0.2) : SIMD3(repeating: 1)
    }

    /// A dark blue sky, a street and the warm glow of a lamp.
    static let lampAtNight = Scene(
        "lamp at night",
        colors: [pixel(0.03, 0.04, 0.09), pixel(0.07, 0.06, 0.05), pixel(0.30, 0.23, 0.14)]
    ) { x, y in
        let distance = (((x - 0.5) * 1.5) * ((x - 0.5) * 1.5) + (y - 0.5) * (y - 0.5)).squareRoot()
        guard distance > 0.025 else { return SIMD3(1, 0.95, 0.8) }
        let glow = max(0, 1 - distance / 0.25)
        let unlit = y < 0.69 ? SIMD3(0.03, 0.04, 0.09) : SIMD3(0.07, 0.06, 0.05)
        return unlit + SIMD3(0.55, 0.38, 0.15) * (glow * glow)
    }

    /// A gray road between green hills, under a blue sky that gets pale at the
    /// horizon, all in orange light. The colors are those of the road.
    static let roadInOrangeLight = Scene(
        "road in orange light",
        colors: [0.4, 0.5, 0.6].map { pixel(1.08 * $0, 0.98 * $0, 0.82 * $0) }
    ) { x, y in
        let color: SIMD3<Double>
        if y < 0.5 {
            color = SIMD3(0.30, 0.52, 0.85) + SIMD3(0.55, 0.38, 0.10) * (y / 0.5)
        } else if abs(x - 0.5) < (y - 0.4) * 0.4 {
            color = SIMD3(repeating: 0.7 - 0.35 * y + 0.05 * Double(Int(x * 119) % 8) / 7)
        } else {
            color = SIMD3(0.75, 1, 0.35) * (0.03 + 0.45 * Double(Int(x * 119 + y * 158) % 20) / 19)
        }
        return color * SIMD3(1.08, 0.98, 0.82)
    }
}

@Suite struct AutoWhiteBalanceTests {
    private let switches = AutomaticFixSwitches(whiteBalance: true)

    @Test func aColorCastBecomesNeutral() throws {
        let cast = (1.05, 1.0, 0.95)
        let values = AutomaticFixValues(for: switches, from: try sample(ramp(0, 0.9, tint: cast)))
        for gray in [0.4, 0.5, 0.6] {
            let before = pixel(gray * cast.0, gray * cast.1, gray * cast.2)
            #expect(spread(SIMD3<Float>(before) / 255) > 0.035)
            #expect(spread(fixed(before, values)) < 0.02, "gray \(gray)")
        }
        // White must stay white, so light grays lose only a part of the cast.
        let light = pixel(0.7 * cast.0, 0.7 * cast.1, 0.7 * cast.2)
        #expect(spread(fixed(light, values)) < spread(SIMD3<Float>(light) / 255) / 2)
    }

    @Test func blackStaysBlackAndWhiteStaysWhite() throws {
        let values = AutomaticFixValues(for: switches, from: try sample(ramp(0, 0.9, tint: (1.1, 1, 0.9))))
        #expect(values.whiteBalance != .neutral)
        #expect(fixed(Pixel(0, 0, 0), values) == .zero)
        #expect(fixed(Pixel(255, 255, 255), values) == .one)
    }

    @Test func aSunsetStaysWarm() throws {
        let values = AutomaticFixValues(for: switches, from: try sample(sunset))
        // On, but without effect.
        #expect(values.whiteBalance == .neutral)
        // The sunset is why: with a gray road in the photo, the fix does work.
        let road = ramp(0.3, 0.7, tint: (1.05, 1, 0.95), count: 200)
        let withRoad = AutomaticFixValues(for: switches, from: try sample(sunset + road))
        #expect(withRoad.whiteBalance != .neutral)
    }

    /// Their colors are pale, but they aren't gray things in colored light.
    @Test(arguments: [Scene.forest, .sea, .hazySunset, .sepia])
    fileprivate func paleColorsThatFillThePhotoStay(scene: Scene) throws {
        let values = AutomaticFixValues(for: switches, from: try sample(scene.pixels))
        #expect(values.whiteBalance != nil)
        for color in scene.colors {
            #expect(change(color, values) < 0.02, "\(color)")
        }
    }

    /// It could be a brown road, so it only gets a little less brown.
    @Test func aRoadInOrangeLightGetsLessBrown() throws {
        let scene = Scene.roadInOrangeLight
        let values = AutomaticFixValues(for: switches, from: try sample(scene.pixels))
        for color in scene.colors {
            let after = fixed(color, values)
            #expect(spread(after) < spread(SIMD3<Float>(color) / 255) - 0.01, "\(color)")
            #expect(after.x > after.y && after.y > after.z)
        }
    }

    @Test(arguments: [(4, false), (5, true)])
    func itNeedsEnoughNeutralMidtones(percent: Int, isFixed: Bool) throws {
        let neutral = [Pixel](repeating: pixel(0.55, 0.5, 0.45), count: percent)
        let colorful = [Pixel](repeating: pixel(0.8, 0.3, 0.1), count: 100 - percent)
        let values = AutomaticFixValues(for: switches, from: try sample(neutral + colorful))
        #expect((values.whiteBalance != .neutral) == isFixed)
    }

    /// Noise spreads the tint of a gray thing a little.
    @Test func similarTintsCountTogether() throws {
        let neutral = [pixel(0.515, 0.5, 0.485), pixel(0.53, 0.5, 0.47), pixel(0.545, 0.5, 0.455)]
        let colorful = [Pixel](repeating: pixel(0.8, 0.3, 0.1), count: 91)
        let photo = try sample(neutral + neutral + neutral + colorful)
        #expect(AutomaticFixValues(for: switches, from: photo).whiteBalance != .neutral)
    }

    @Test(arguments: [
        ("dark", pixel(0.17, 0.15, 0.13)), ("bright", pixel(0.98, 0.88, 0.80)),
        ("colorful", pixel(0.8, 0.5, 0.3)),
    ])
    func onlyMidtonesWithLittleColorCount(name: String, other: SIMD3<UInt8>) throws {
        let gray = [Pixel](repeating: pixel(0.5, 0.5, 0.5), count: 200)
        let others = [Pixel](repeating: other, count: 800)
        let values = AutomaticFixValues(for: switches, from: try sample(gray + others))
        let balance = try #require(values.whiteBalance)
        for factor in [balance.red, balance.green, balance.blue] {
            #expect(abs(factor - 1) < 1e-5, "\(name)")
        }
    }

    /// The pale parts of the sky have as little color as a gray road under orange light.
    @Test(arguments: [(1.0, 1.0, 1.0), (1.05, 1.0, 0.95)])
    func aPaleSkyDoesntTintAGrayRoad(cast: (Double, Double, Double)) throws {
        let road = ramp(0.3, 0.7, tint: cast, count: 300)
        let sky = (0..<700).map { step in
            let height = Double(step) / 699
            return pixel(
                (0.7 - 0.4 * height) * cast.0, (0.78 - 0.28 * height) * cast.1,
                (0.86 - 0.04 * height) * cast.2
            )
        }
        let values = AutomaticFixValues(for: switches, from: try sample(road + sky))
        let gray = pixel(0.45 * cast.0, 0.45 * cast.1, 0.45 * cast.2)
        #expect(spread(fixed(gray, values)) < 0.02)
    }

    @Test func aStrongCastOnlyBecomesWeaker() throws {
        let cast = pixel(0.75, 0.75, 0.68)
        let values = AutomaticFixValues(
            for: switches, from: try sample(ramp(0.65, 0.78, tint: (1, 1, 0.905)) + [pixel(0, 0, 0)])
        )
        #expect(values.whiteBalance?.blue == AutomaticFixLimits.strongestBalance)
        let after = fixed(cast, values)
        #expect(spread(after) < spread(SIMD3<Float>(cast) / 255))
        #expect(after.z < after.x)
    }
}

@Suite struct AutoLevelsAndContrastTests {
    @Test func contrastStretchesAllColorsInTheSameWay() throws {
        let values = AutomaticFixValues(
            for: AutomaticFixSwitches(contrast: true),
            from: try sample(ramp(0.08, 0.9, tint: (1, 0.9, 0.8)))
        )
        let range = try #require(ranges(values).first)
        #expect(ranges(values).count == 1)
        // From the darkest of all three to the lightest of all three.
        #expect(abs(range.black - 0.8 * 0.08) < 0.01)
        #expect(abs(range.white - 0.9) < 0.01)
        let curves = values.toneCurves()
        #expect(curves.red == curves.green && curves.green == curves.blue)
        #expect(curves.red[26] < 26 / 255)
        #expect(curves.red[217] > 217 / 255)
    }

    @Test func levelsStretchEachColor() throws {
        let photo = ramp(0.06, 0.98, tint: (1, 0.985, 0.97))
        let values = AutomaticFixValues(for: AutomaticFixSwitches(levels: true), from: try sample(photo))
        let found = ranges(values)
        #expect(found.count == 3)
        for (range, tint) in zip(found, [1, 0.985, 0.97]) {
            #expect(abs(range.black - 0.06 * tint) < 0.008)
            #expect(abs(range.white - 0.98 * tint) < 0.008)
        }
        let light = pixel(0.9, 0.9 * 0.985, 0.9 * 0.97)
        #expect(spread(fixed(light, values)) < 0.01)
    }

    @Test func levelsReduceAStrongCastOnlyALittle() throws {
        let tint = (1.0, 0.95, 0.88)
        let values = AutomaticFixValues(
            for: AutomaticFixSwitches(levels: true), from: try sample(ramp(0.06, 0.98, tint: tint))
        )
        let light = pixel(0.9 * tint.0, 0.9 * tint.1, 0.9 * tint.2)
        let after = fixed(light, values)
        #expect(spread(after) < spread(SIMD3<Float>(light) / 255) - 0.015)
        #expect(after.x > after.y && after.y > after.z)
    }

    /// All dark and light parts of a sunset have a color of their own. Black and white
    /// for each color would turn its orange yellow.
    @Test func levelsKeepASunsetWarm() throws {
        let scene = Scene.hazySunset
        let values = AutomaticFixValues(for: AutomaticFixSwitches(levels: true), from: try sample(scene.pixels))
        #expect(!values.changesNothing)
        for color in scene.colors.dropFirst() {
            let before = SIMD3<Float>(color) / 255
            let after = fixed(color, values)
            #expect(after.x - after.y > (before.x - before.y) * 0.8, "\(color)")
            #expect(after.x - after.z > (before.x - before.z) * 0.9, "\(color)")
        }
    }

    /// A blue button is the only thing without red, so only green and blue have a
    /// darkest tone above black.
    @Test func levelsKeepAScreenshotGray() throws {
        let scene = Scene.screenshot
        let values = AutomaticFixValues(for: AutomaticFixSwitches(levels: true), from: try sample(scene.pixels))
        #expect(!values.changesNothing)
        for color in scene.colors {
            #expect(spread(fixed(color, values)) < 0.035, "\(color)")
        }
    }

    /// Compared with Auto Contrast, which keeps the balance of the colors.
    @Test(arguments: [Scene.hazySunset, .screenshot, .lampAtNight])
    fileprivate func levelsShiftColorsOnlyALittle(scene: Scene) throws {
        let photo = try sample(scene.pixels)
        let levels = AutomaticFixValues(for: AutomaticFixSwitches(levels: true), from: photo)
        let contrast = AutomaticFixValues(for: AutomaticFixSwitches(contrast: true), from: photo)
        #expect(!levels.changesNothing)
        for color in scene.colors {
            let difference = fixed(color, levels) - fixed(color, contrast)
            #expect(max(difference.max(), -difference.min()) < 0.04, "\(color)")
        }
    }

    @Test(arguments: [AutomaticFixSwitches(levels: true), AutomaticFixSwitches(contrast: true)])
    func fogStaysFog(switches: AutomaticFixSwitches) throws {
        let values = AutomaticFixValues(for: switches, from: try sample(ramp(0.5, 0.75)))
        let darkest = fixed(pixel(0.5, 0.5, 0.5), values).x
        let lightest = fixed(pixel(0.75, 0.75, 0.75), values).x
        #expect(darkest > 0.4)
        #expect(lightest < 0.95)
        #expect(lightest - darkest > 0.3)
    }

    @Test(arguments: [
        (AutomaticFixSwitches(levels: true), 3), (AutomaticFixSwitches(contrast: true), 1),
    ])
    func singleDotsDontDecide(switches: AutomaticFixSwitches, rangeCount: Int) throws {
        let photo = ramp(0.05, 0.9)
        let dots = [Pixel(0, 0, 0), Pixel(255, 255, 255)]
        let without = ranges(AutomaticFixValues(for: switches, from: try sample(photo)))
        let with = ranges(AutomaticFixValues(for: switches, from: try sample(photo + dots)))
        #expect(without.count == rangeCount && with.count == rangeCount)
        for (without, with) in zip(without, with) {
            #expect(with.black > 0.045 && with.white < 0.905)
            #expect(abs(with.black - without.black) < 0.005)
            #expect(abs(with.white - without.white) < 0.005)
        }
    }
}

@Suite struct AutomaticFixSwitchesTests {
    @Test func turningOnLevelsTurnsOffWhiteBalanceAndContrast() {
        var switches = AutomaticFixSwitches(whiteBalance: true, contrast: true, colors: true)
        switches.levels = true
        #expect(switches.levels && !switches.whiteBalance && !switches.contrast && switches.colors)
        #expect(switches == AutomaticFixSwitches(levels: true, colors: true))
    }

    @Test func turningOnWhiteBalanceOrContrastTurnsOffLevels() {
        var switches = AutomaticFixSwitches(levels: true, colors: true)
        switches.whiteBalance = true
        #expect(switches == AutomaticFixSwitches(whiteBalance: true, colors: true))
        #expect(switches.whiteBalance && !switches.levels && !switches.contrast && switches.colors)

        switches = AutomaticFixSwitches(levels: true, colors: true)
        switches.contrast = true
        #expect(switches == AutomaticFixSwitches(contrast: true, colors: true))
        #expect(switches.contrast && !switches.levels && !switches.whiteBalance && switches.colors)
    }

    @Test func whiteBalanceAndContrastGoTogether() {
        var switches = AutomaticFixSwitches(whiteBalance: true)
        switches.contrast = true
        #expect(switches.whiteBalance && switches.contrast)
        switches.whiteBalance = false
        #expect(!switches.whiteBalance && switches.contrast)
        switches.whiteBalance = true
        switches.contrast = false
        #expect(switches == AutomaticFixSwitches(whiteBalance: true))
    }

    @Test func turningOffChangesNoOtherFix() {
        var switches = AutomaticFixSwitches(levels: true)
        switches.whiteBalance = false
        switches.contrast = false
        #expect(switches.levels)
        switches.levels = false
        #expect(switches == AutomaticFixSwitches())

        switches = AutomaticFixSwitches(whiteBalance: true, contrast: true)
        switches.levels = false
        #expect(switches.whiteBalance && switches.contrast)
    }
}

@Suite struct AutoColorsTests {
    private let switches = AutomaticFixSwitches(colors: true)

    @Test func palePhotosGetMoreThanColorfulOnes() throws {
        let pale = try sample(ramp(0.1, 0.9, tint: (1, 0.95, 0.9)))
        let colorful = try sample((0..<100).map { _ in pixel(0.9, 0.2, 0.1) } + ramp(0, 0.1, count: 10))
        let paleBoost = try #require(AutomaticFixValues(for: switches, from: pale).colors)
        let colorfulBoost = try #require(AutomaticFixValues(for: switches, from: colorful).colors)
        #expect(paleBoost.amount > 0.2)
        #expect(colorfulBoost == .unchanged)
    }

    @Test func colorsGetStrongerAndGrayStaysGray() {
        let color = SIMD3<Float>(0.6, 0.5, 0.45)
        let boosted = ColorBoost.boosted(color, by: 0.25)
        #expect(spread(boosted) > spread(color) * 1.15)
        #expect(abs(ColorBoost.brightness(of: boosted) - ColorBoost.brightness(of: color)) < 0.001)
        for step in 0...255 {
            let gray = SIMD3<Float>(repeating: Float(step) / 255)
            #expect(spread(ColorBoost.boosted(gray, by: 1)) < 1e-6)
        }
    }

    @Test func strongColorsMoveLessThanPaleOnes() {
        func gain(_ color: SIMD3<Float>) -> Float {
            spread(ColorBoost.boosted(color, by: 0.25)) / spread(color)
        }
        #expect(gain(SIMD3(0.75, 0.45, 0.25)) < gain(SIMD3(0.55, 0.5, 0.45)) - 0.05)
    }

    @Test func colorsNeverLeaveTheRange() {
        let steps: [Float] = [0, 0.25, 0.5, 0.75, 1]
        for red in steps {
            for green in steps {
                for blue in steps {
                    let color = ColorBoost.boosted(SIMD3(red, green, blue), by: 1)
                    #expect(color.min() >= 0 && color.max() <= 1)
                }
            }
        }
    }
}

@Suite struct AutomaticFixesTogetherTests {
    @Test func contrastStartsFromTheBalancedPhoto() throws {
        let photo = try sample(ramp(0.05, 1, tint: (1, 0.95, 0.88)))
        let values = AutomaticFixValues(
            for: AutomaticFixSwitches(whiteBalance: true, contrast: true), from: photo
        )
        let balance = try #require(values.whiteBalance)
        #expect(balance != .neutral)
        let original = ranges(AutomaticFixValues(for: AutomaticFixSwitches(levels: true), from: photo))
        #expect(original.count == 3)
        let darkest = zip(original, [balance.red, balance.green, balance.blue]).map {
            WhiteBalance.balanced($0.black, by: $1)
        }
        #expect(ranges(values).map(\.black) == [try #require(darkest.min())])
        // White balance itself doesn't depend on what follows.
        #expect(balance
            == AutomaticFixValues(for: AutomaticFixSwitches(whiteBalance: true), from: photo).whiteBalance)
    }

    @Test(arguments: [
        AutomaticFixSwitches(whiteBalance: true), AutomaticFixSwitches(whiteBalance: true, contrast: true),
        AutomaticFixSwitches(levels: true),
    ])
    func blueSnowGetsLessBlueButNotBrown(switches: AutomaticFixSwitches) throws {
        let tint = (0.94, 0.97, 1.0)
        let values = AutomaticFixValues(for: switches, from: try sample(ramp(0.6, 1, tint: tint)))
        for light in [0.6, 0.7, 0.8] {
            let before = Float(light * (tint.2 - tint.0))
            let shadow = fixed(pixel(light * tint.0, light * tint.1, light * tint.2), values)
            #expect(shadow.z - shadow.x < before * 0.75, "\(light)")
            // White balance is exact for the average tone only. What it does too much
            // in darker ones must stay below half of the original tint.
            #expect(shadow.x - shadow.z < before / 2, "\(light)")
        }
    }

    @Test func colorsStartFromTheStretchedPhoto() throws {
        let photo = try sample(ramp(0.2, 0.7, tint: (1, 0.8, 0.6)))
        let alone = AutomaticFixValues(for: AutomaticFixSwitches(colors: true), from: photo)
        let after = AutomaticFixValues(
            for: AutomaticFixSwitches(contrast: true, colors: true), from: photo
        )
        // More contrast also means more color, so less is missing.
        let aloneAmount = try #require(alone.colors?.amount)
        let afterAmount = try #require(after.colors?.amount)
        #expect(afterAmount < aloneAmount - 0.01)
    }

    @Test func theSamePixelsInAnyOrderGiveTheSameValues() throws {
        var generator = SplitMix64(seed: 7)
        let photo = goodPhoto + sunset
        for switches in everySwitch {
            let first = AutomaticFixValues(for: switches, from: try sample(photo))
            #expect(first == AutomaticFixValues(for: switches, from: try sample(photo)))
            let shuffled = AutomaticFixValues(
                for: switches, from: try sample(photo.shuffled(using: &generator))
            )
            #expect(numbers(first).count == numbers(shuffled).count)
            #expect(numbers(first).isEmpty == (switches == AutomaticFixSwitches()))
            // Adding in another order may round differently.
            for (one, other) in zip(numbers(first), numbers(shuffled)) {
                #expect(abs(one - other) < 1e-6)
            }
        }
    }

    @Test(arguments: [
        ("one color", [Pixel](repeating: pixel(0.5, 0.45, 0.42), count: 500)),
        ("one color with a dot", [Pixel](repeating: pixel(0.5, 0.45, 0.42), count: 500) + [Pixel(255, 255, 255)]),
        ("almost black", ramp(0, 0.04)),
        ("almost white", ramp(0.96, 1)),
        ("a single pixel", [pixel(0.6, 0.5, 0.5)]),
        ("nothing", []),
    ])
    fileprivate func somePhotosStayAsTheyAre(name: String, photo: [SIMD3<UInt8>]) throws {
        for switches in everySwitch {
            let values = AutomaticFixValues(for: switches, from: try sample(photo))
            #expect(values.changesNothing, "\(name)")
            // Which fixes are on can still be read from the values.
            #expect((values.whiteBalance != nil) == switches.whiteBalance)
            #expect((values.stretch != nil) == (switches.levels || switches.contrast))
            #expect((values.colors != nil) == switches.colors)
        }
    }

    @Test func aGoodPhotoHardlyChanges() throws {
        for switches in allFixes {
            let values = AutomaticFixValues(for: switches, from: try sample(goodPhoto))
            #expect(!values.changesNothing)
            for color in goodPhoto {
                let change = fixed(color, values) - SIMD3<Float>(color) / 255
                #expect(max(change.max(), -change.min()) < 0.04)
            }
        }
    }

    /// 300 made-up photos with random ranges and tints.
    @Test func limitsAreNeverExceeded() throws {
        var generator = SplitMix64(seed: 42)
        for _ in 0..<300 {
            func random() -> Double { Double(generator.next() >> 11) / Double(1 << 53) }
            let (low, high) = (random(), random())
            let tint = (0.4 + random(), 0.4 + random(), 0.4 + random())
            let photo = try sample(
                ramp(low, high, tint: tint, count: 100)
                    + (0..<50).map { _ in pixel(random(), random(), random()) }
            )
            for switches in everySwitch {
                let values = AutomaticFixValues(for: switches, from: photo)
                let strongest = AutomaticFixLimits.strongestBalance
                if let balance = values.whiteBalance {
                    for factor in [balance.red, balance.green, balance.blue] {
                        #expect((1 / strongest...strongest).contains(factor))
                    }
                }
                #expect(ranges(values).count == (switches.levels ? 3 : switches.contrast ? 1 : 0))
                for points in [ranges(values).map(\.black), ranges(values).map(\.white)] {
                    let difference = (points.max() ?? 0) - (points.min() ?? 0)
                    #expect(difference < AutomaticFixLimits.largestLevelsDifference + 1e-9)
                }
                for range in ranges(values) {
                    #expect((0...AutomaticFixLimits.highestBlackPoint).contains(range.black))
                    #expect((AutomaticFixLimits.lowestWhitePoint...1).contains(range.white))
                }
                if let colors = values.colors {
                    #expect((0...AutomaticFixLimits.strongestColorBoost).contains(colors.amount))
                }
                #expect(reloaded(values) == values)
            }
        }
    }
}

@Suite struct AutomaticFixValueTests {
    @Test func numbersThatMakeNoPictureAreRefused() {
        for bad in [Double.nan, .infinity, -.infinity, -1, 0, 0.09, 10.1] {
            #expect(WhiteBalance(red: bad, green: 1, blue: 1) == nil)
            #expect(WhiteBalance(red: 1, green: bad, blue: 1) == nil)
            #expect(WhiteBalance(red: 1, green: 1, blue: bad) == nil)
        }
        for bad in [Double.nan, .infinity, -.infinity, -0.1, 1.1] {
            #expect(ToneRange(black: bad, white: 1) == nil)
            #expect(ToneRange(black: 0, white: bad) == nil)
            #expect(ColorBoost(amount: bad) == nil)
        }
        #expect(ToneRange(black: 0.5, white: 0.5) == nil)
        #expect(ToneRange(black: 0.8, white: 0.2) == nil)
        #expect(ToneRange(black: 0.5, white: 0.55) == nil)
    }

    /// A later version may have tighter limits. What was saved before still loads.
    @Test func valuesBeyondTodaysLimitsCanBeLoaded() {
        #expect(WhiteBalance(red: AutomaticFixLimits.strongestBalance * 2, green: 1, blue: 1) != nil)
        #expect(ToneRange(
            black: AutomaticFixLimits.highestBlackPoint * 2,
            white: AutomaticFixLimits.lowestWhitePoint - 0.2
        ) != nil)
        #expect(ColorBoost(amount: AutomaticFixLimits.strongestColorBoost * 2) != nil)
    }

    @Test func curvesNeverFallAndStayInRange() throws {
        let factors = [0.1, 0.8, 1, 1.25, 10]
        for factor in factors {
            for range in [ToneRange.full, try #require(ToneRange(black: 0.3, white: 0.4))] {
                let curves = AutomaticFixValues(
                    whiteBalance: WhiteBalance(red: factor, green: 1, blue: 1),
                    stretch: .contrast(range)
                ).toneCurves()
                #expect(curves.red.count == 256)
                #expect(curves.red.first == 0 && curves.red.last == 1)
                #expect(zip(curves.red, curves.red.dropFirst()).allSatisfy { $0 <= $1 })
            }
        }
    }

    @Test func aSampleHasALimit() {
        #expect(PhotoSample(pixels: ramp(0, 1, count: PhotoSample.maxCount)) != nil)
        #expect(PhotoSample(pixels: ramp(0, 1, count: PhotoSample.maxCount + 1)) == nil)
    }
}

private func numbers(_ values: AutomaticFixValues) -> [Double] {
    [values.whiteBalance].compactMap(\.self).flatMap { [$0.red, $0.green, $0.blue] }
        + ranges(values).flatMap { [$0.black, $0.white] }
        + [values.colors].compactMap { $0?.amount }
}

/// The values after saving them as numbers and loading them again.
private func reloaded(_ values: AutomaticFixValues) -> AutomaticFixValues {
    func reloaded(_ range: ToneRange) -> ToneRange {
        ToneRange(black: range.black, white: range.white) ?? .full
    }
    let stretch: ToneStretch? = switch values.stretch {
    case .levels(let red, let green, let blue): .levels(reloaded(red), reloaded(green), reloaded(blue))
    case .contrast(let range): .contrast(reloaded(range))
    case nil: nil
    }
    return AutomaticFixValues(
        whiteBalance: values.whiteBalance.flatMap {
            WhiteBalance(red: $0.red, green: $0.green, blue: $0.blue)
        },
        stretch: stretch,
        colors: values.colors.flatMap { ColorBoost(amount: $0.amount) }
    )
}
