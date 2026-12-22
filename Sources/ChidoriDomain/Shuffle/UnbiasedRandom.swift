/// Random numbers in a range and shuffling, for the shuffle strategies.
///
/// Swift has `Int.random(in:using:)` and `shuffled(using:)`, but doesn't promise
/// that they turn the same random bits into the same result in every version.
/// A saved seed must keep its order, so both are written out here.
extension SplitMix64 {
    /// A random number in `0..<bound`, each equally likely.
    ///
    /// `next() % bound` would favor small numbers, because 2^64 possible values
    /// rarely divide evenly among `bound` results. This is Lemire's method: it
    /// scales the value to the range by multiplying, which gives a 128-bit
    /// product whose upper half is the result. The lower half shows whether the
    /// value is one of the few too many, and then another one is drawn.
    ///
    /// - Parameter bound: At least 1; there is no number below 0.
    mutating func number(below bound: UInt64) -> UInt64 {
        precondition(bound > 0, "there is no number below 0")
        var product = next().multipliedFullWidth(by: bound)
        if product.low < bound {
            // 2^64 modulo bound. 2^64 itself doesn't fit in 64 bits, but
            // `0 &- bound`, which wraps around to 2^64 - bound, has the same
            // remainder.
            let tooMany = (0 &- bound) % bound
            while product.low < tooMany {
                product = next().multipliedFullWidth(by: bound)
            }
        }
        return product.high
    }

    /// Shuffles the elements of `range` without favoring any order, and leaves
    /// the others alone (Fisher–Yates).
    ///
    /// With ideal random numbers every order would be equally likely. A 64-bit
    /// seed starts only 2^64 different sequences, and 21 elements already have
    /// more orders than that, so not each of them can come up.
    ///
    /// `inout` hands the caller's array over for changing in place, without a
    /// copy. A range of 0 or 1 elements uses no random number.
    mutating func shuffle<Element>(
        _ elements: inout [Element],
        in range: Range<Int>,
        cancellation: inout CancellationCheck
    ) throws {
        // From the last place to the second: put a random one of the elements
        // that don't have a place yet there.
        for place in stride(from: range.upperBound - 1, to: range.lowerBound, by: -1) {
            try cancellation.step()
            let choices = UInt64(place - range.lowerBound + 1)
            // Below `choices`, which came from an Int, so it fits in one.
            elements.swapAt(place, range.lowerBound + Int(number(below: choices)))
        }
    }
}
