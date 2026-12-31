internal import RasterWebPCore

/// The quantization of the coefficients of one kind of block. RFC 6386, section 14.1.
///
/// All blocks are in coding order here, so the DC coefficient comes first.
struct BlockQuantizer {
    /// The step of each coefficient.
    private let steps: SIMD16<Int16>

    /// `1 / step` with 20 fraction bits.
    private let reciprocals: SIMD16<UInt32>

    /// What is added before rounding down, with 20 fraction bits.
    private let roundings: SIMD16<UInt32>

    /// - Parameter rounding: The fraction from which on AC coefficients are rounded up is
    ///   `1 - rounding / 100`. Less than half of them round up, because small levels cost more bits
    ///   than they are worth.
    init(dc: Int, ac: Int, rounding: Int = 40) {
        func values(_ dc: Int, _ ac: Int) -> SIMD16<Int> {
            var result = SIMD16(repeating: ac)
            result[0] = dc
            return result
        }
        steps = SIMD16(truncatingIfNeeded: values(dc, ac))
        reciprocals = SIMD16(truncatingIfNeeded: values((1 << 20 + dc / 2) / dc, (1 << 20 + ac / 2) / ac))
        // DC is rounded to the nearest level.
        roundings = SIMD16(truncatingIfNeeded: values(1 << 19, 1 << 20 * rounding / 100))
    }

    /// Returns the levels of a block.
    ///
    /// Coefficients are at most 16,320 and their step is at least 8 where they are larger than
    /// 4,096, so the products fit in 32 bits and the levels in the format's 11 bits.
    @inline(always)
    func quantize(_ coefficients: CoefficientBlock) -> CoefficientBlock {
        let products = SIMD16<UInt32>(converting: coefficients.magnitudes) &* reciprocals
        let levels = CoefficientBlock(converting: (products &+ roundings) &>> 20)
        let sign = coefficients &>> 15
        return (levels ^ sign) &- sign
    }

    @inline(always)
    func dequantize(_ levels: CoefficientBlock) -> CoefficientBlock {
        levels &* steps
    }

    /// Returns the levels that give the best balance between their distortion and their size.
    ///
    /// Every position chooses between the nearest level, the one below it, and zero. Starting at
    /// the last position, the cheapest way to code the rest of the block is found for each context
    /// that the position before it can leave behind.
    ///
    /// - Parameters:
    ///   - distortionShift: The distortion of a squared coefficient error of 1, as a power of two.
    ///   - lambda: The distortion that is worth 1/256 bit.
    ///   - choices: Working memory for 16 values.
    func optimize(
        _ coefficients: CoefficientBlock,
        type: Int,
        first: Int,
        context: Int,
        distortionShift: Int64,
        lambda: Int64,
        costs: Span<UInt16>,
        choices: inout MutableSpan<SIMD4<Int16>>
    ) -> CoefficientBlock {
        // Behind the last coefficient that rounds to more than zero, every level is zero.
        let magnitudes = coefficients.magnitudes
        let rounded = SIMD16<UInt32>(converting: magnitudes) &* reciprocals &+ 1 &<< 19
        let nearest = CoefficientBlock(converting: rounded &>> 20)
        let count = nearest.significantCount
        guard count > first else { return CoefficientBlock(repeating: 0) }

        // The best cost from the next position on, for each context there. A block does not end
        // with a zero.
        let impossible = Int64.max / 2
        var next = SIMD4<Int64>(impossible, 0, 0, 0)
        if count < 16 {
            next = lambda &* TokenCosts.costsOfEnd(type: type, position: count, table: costs)
            next[0] = impossible
        }
        // The distortion if every coefficient from the current position on becomes zero, without
        // the ones that are zero anyway.
        var remainder: Int64 = 0
        var position = count &- 1
        while position >= first {
            let magnitude = Int64(magnitudes[position])
            let step = Int64(steps[position])
            let nearest = Int(nearest[position])
            remainder &+= (magnitude &* magnitude) &<< distortionShift

            // The choice of -1 ends the block.
            var best = remainder &+ lambda &* TokenCosts.costsOfEnd(type: type, position: position, table: costs)
            best[0] = .max
            var choice = SIMD4<Int16>(repeating: -1)
            var level = nearest
            while level >= 0 {
                let error = magnitude &- Int64(level) &* step
                let rest = (error &* error) &<< distortionShift &+ next[TokenCosts.context(after: level)]
                let total =
                    rest &+ lambda &* TokenCosts.costs(ofLevel: level, type: type, position: position, table: costs)
                for context in 0..<4 where total[context] < best[context] {
                    best[context] = total[context]
                    choice[context] = Int16(truncatingIfNeeded: level)
                }
                // After the nearest level and the one below it, only zero is tried.
                level = level == nearest || level == 0 ? level &- 1 : 0
            }
            next = best
            choices[position] = choice
            position &-= 1
        }

        var levels = CoefficientBlock(repeating: 0)
        var context = context
        position = first
        while position < count {
            let level = choices[position][context]
            if level < 0 { break }
            levels[position] = coefficients[position] < 0 ? 0 &- level : level
            context = TokenCosts.context(after: Int(level))
            position &+= 1
        }
        return levels
    }
}

/// The quantizers of a segment, and how its bits are weighed against distortion.
struct SegmentQuantizer {
    let luma: BlockQuantizer
    let secondOrder: BlockQuantizer
    let chroma: BlockQuantizer

    /// The step of the AC coefficients of luma and chroma.
    private let acStep: Int

    /// The distortion that is worth 1/256 bit when modes are chosen. Distortions are squared
    /// errors of pixels with 16 fraction bits, so a bit is worth `5 / 256` times the square of the
    /// step.
    let lambda: Int64

    /// The same when levels are chosen. It is smaller, because the levels that cost the most bits
    /// for their squared error are the ones that keep fine texture visible.
    let levelLambda: Int64

    init(index: Int) {
        let dc = Int(VP8Tables.dcQuantizers[index])
        let ac = Int(VP8Tables.acQuantizers[index])
        luma = BlockQuantizer(dc: dc, ac: ac)
        secondOrder = BlockQuantizer(dc: 2 * dc, ac: max(ac * 155 / 100, 8))
        chroma = BlockQuantizer(dc: min(dc, 132), ac: ac, rounding: 44)
        acStep = ac
        lambda = Int64(5 * ac * ac)
        levelLambda = Int64(3 * ac * ac)
    }

    /// Ranks a prediction before its levels are known.
    ///
    /// - Parameters:
    ///   - magnitudes: The sum of the magnitudes of ``BlockTransforms/hadamardMagnitudes(_:)``.
    ///   - bits: The cost of the mode in 1/256 bits. A bit is worth about a quarter of a step in
    ///     a coefficient.
    @inline(always)
    func score(magnitudes: Int, bits: Int) -> Int64 {
        Int64(magnitudes) &<< 9 &+ Int64(acStep) &* Int64(bits) &* 2
    }
}
