/// Estimated sizes in fixed-point bits, so that every decision of the encoder, and so every file,
/// is the same on every platform.
///
/// Floating-point `log2` may differ in its last bit between math libraries, which could tip a
/// decision. These logarithms use integer arithmetic only.
enum CostModel {
    /// The number of fraction bits of a cost: a cost of `1 << fractionBits` is one bit.
    static var fractionBits: Int { 16 }

    /// The number of values whose logarithm is in the table.
    private static var tableSize: Int { 4096 }

    /// `log2(n)` for every `n` below `tableSize`, with 16 fraction bits. `log2(0)` is stored as 0.
    static let log2Table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 4096)
        for value in 2..<4096 {
            table[value] = log2(exactly: UInt32(value))
        }
        return table
    }()

    /// Computes `log2(value)` with 16 fraction bits by repeated squaring of the mantissa.
    ///
    /// The mantissa is a fixed-point number in [1, 2) with 31 fraction bits. Squaring it doubles
    /// its logarithm, so the fraction bits of the logarithm appear one by one, as the squares
    /// reach 2.
    private static func log2(exactly value: UInt32) -> UInt32 {
        let exponent = UInt32(31 &- value.leadingZeroBitCount)
        var mantissa = UInt64(value) &<< UInt64(31 &- exponent)
        var fraction: UInt32 = 0
        for _ in 0..<16 {
            // The mantissa is below 2^32, so its square fits in 64 bits.
            mantissa = (mantissa &* mantissa) &>> 31
            fraction &<<= 1
            if mantissa >= 1 &<< 32 {
                fraction |= 1
                mantissa &>>= 1
            }
        }
        return exponent &<< 16 | fraction
    }

    /// Returns `log2(value)` with 16 fraction bits. Values beyond the table use its 12 leading
    /// bits, which is accurate to about 0.0004 bits.
    @inline(always)
    static func log2(_ value: UInt32, table: Span<UInt32>) -> UInt32 {
        if value < 4096 {
            return table[Int(truncatingIfNeeded: value)]
        }
        let shift = UInt32(20 &- value.leadingZeroBitCount)
        return table[Int(truncatingIfNeeded: value &>> shift)] &+ shift &<< 16
    }

    /// Estimates the size of a histogram's symbols coded with a prefix code of its own.
    ///
    /// The estimate is the entropy, but at least `symbolsPerCode` bits per symbol when two or
    /// more symbols are used, because a prefix code spends at least one bit on every code.
    /// `symbolsPerCode` is how many values share one code, as when color indexes are bundled.
    static func estimatedBits(_ histogram: Span<UInt32>, symbolsPerCode: Int = 1, table: Span<UInt32>) -> UInt64 {
        var total: UInt64 = 0
        var sum: UInt64 = 0
        var usedCount = 0
        var index = 0
        while index < histogram.count {
            let count = histogram[index]
            if count != 0 {
                total &+= UInt64(count)
                sum &+= UInt64(count) &* UInt64(log2(count, table: table))
                usedCount &+= 1
            }
            index &+= 1
        }
        guard usedCount > 1 else { return 0 }
        // The total of a channel is at most 16383² values, so `log2` of it fits the table method.
        let totalLog = UInt64(log2(UInt32(truncatingIfNeeded: min(total, UInt64(UInt32.max))), table: table))
        let entropy = (total &* totalLog).subtractingSaturated(sum)
        let floor = (total &<< 16) / UInt64(symbolsPerCode)
        return max(entropy, floor)
    }

    /// Estimates the size of the symbols of two histograms added together, as `estimatedBits`
    /// does for one, plus the size of the code's description.
    static func estimatedCost(_ first: Span<UInt32>, plus second: Span<UInt32>, table: Span<UInt32>) -> UInt64 {
        var total: UInt64 = 0
        var sum: UInt64 = 0
        var usedCount = 0
        var index = 0
        while index < first.count {
            let count = first[index] &+ second[index]
            if count != 0 {
                total &+= UInt64(count)
                sum &+= UInt64(count) &* UInt64(log2(count, table: table))
                usedCount &+= 1
            }
            index &+= 1
        }
        let description = descriptionBits(usedCount: usedCount)
        guard usedCount > 1 else { return description }
        let totalLog = UInt64(log2(UInt32(truncatingIfNeeded: min(total, UInt64(UInt32.max))), table: table))
        return max((total &* totalLog).subtractingSaturated(sum), total &<< 16) &+ description
    }

    /// Estimates the size of a code's description, with 16 fraction bits.
    ///
    /// One or two symbols take a short simple code. Otherwise the code length code takes about
    /// 60 bits, and each used symbol's length about 3 bits; the unused symbols between them
    /// cost little, because runs of zeros are coded together.
    static func estimatedDescriptionBits(_ histogram: Span<UInt32>) -> UInt64 {
        var usedCount = 0
        var index = 0
        while index < histogram.count {
            if histogram[index] != 0 {
                usedCount &+= 1
            }
            index &+= 1
        }
        return descriptionBits(usedCount: usedCount)
    }

    private static func descriptionBits(usedCount: Int) -> UInt64 {
        let bits = usedCount <= 1 ? 4 : usedCount == 2 ? 20 : 60 &+ 3 &* usedCount
        return UInt64(bits) &<< 16
    }

    /// The prior counts of the adaptive costs: small signed residuals are likely.
    ///
    /// They act like about 2700 earlier samples, so the first blocks of an image are judged by
    /// how small their residuals are, and later blocks by the image's own statistics.
    static let residualPrior: [UInt32] = (0..<256).map { value in
        let magnitude = abs(Int(Int8(truncatingIfNeeded: value)))
        return UInt32(1 + 255 / (1 + magnitude))
    }

    /// Updates the cost tables of one or more channels from their histograms and the prior.
    ///
    /// Each channel has 256 entries in both arrays. A cost is `log2(total / count)` with 8
    /// fraction bits, where every count includes the prior.
    static func updateCosts(
        _ costs: inout [UInt32],
        histogram: [UInt32],
        table: Span<UInt32>,
        prior: Span<UInt32>
    ) {
        var channel = 0
        while channel < histogram.count {
            var total: UInt32 = 0
            for value in 0..<256 {
                total &+= histogram[channel &+ value] &+ prior[value]
            }
            let totalLog = log2(total, table: table)
            for value in 0..<256 {
                let count = histogram[channel &+ value] &+ prior[value]
                costs[channel &+ value] = (totalLog &- log2(count, table: table)) &>> 8
            }
            channel &+= 256
        }
    }
}

extension UInt64 {
    /// The difference, or zero when `other` is larger.
    @inline(always)
    fileprivate func subtractingSaturated(_ other: UInt64) -> UInt64 {
        self > other ? self &- other : 0
    }
}
