extension SplitMix64 {
    /// A random number in `0..<bound`.
    mutating func number(below bound: UInt64) -> UInt64 {
        bound
    }

    /// Shuffles the elements of `range`.
    mutating func shuffle<Element>(
        _ elements: inout [Element],
        in range: Range<Int>,
        cancellation: inout CancellationCheck
    ) throws {}
}
