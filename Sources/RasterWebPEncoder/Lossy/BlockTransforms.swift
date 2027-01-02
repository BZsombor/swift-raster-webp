/// The transforms of 4x4 blocks: the inverse ones of RFC 6386, section 14, and the forward ones,
/// which the RFC leaves to the encoder and which are derived from them.
enum BlockTransforms {
    private typealias Quad = SIMD4<Int32>

    /// Transforms a residual to frequencies.
    ///
    /// The inverse transform is a DCT whose result is divided by 8, with basis functions that
    /// are twice the orthonormal ones in both directions. Its counterpart is therefore twice the
    /// orthonormal DCT, and an error in a coefficient causes a quarter of its square as squared
    /// error in the pixels.
    @inline(always)
    static func forwardDCT(_ residual: SIMD16<Int16>) -> CoefficientBlock {
        let r = SIMD16<Int32>(converting: residual).rows
        // The first pass transforms columns and keeps three fraction bits.
        let first = butterfly(r.0, r.1, r.2, r.3)
        let c = SIMD16(
            rows: first.even0 &<< 3,
            (first.odd1 &+ 1024) &>> 11,
            first.even2 &<< 3,
            (first.odd3 &+ 1024) &>> 11
        ).columns
        // The second pass transforms rows, removes those bits and halves the result.
        let second = butterfly(c.0, c.1, c.2, c.3)
        let t = SIMD16(
            rows: (second.even0 &+ 8) &>> 4,
            (second.odd1 &+ 131_072) &>> 18,
            (second.even2 &+ 8) &>> 4,
            (second.odd3 &+ 131_072) &>> 18
        ).columns
        return CoefficientBlock(converting: SIMD16(rows: t.0, t.1, t.2, t.3))
    }

    /// One pass of the forward DCT. The odd outputs have 14 fraction bits, which the constants
    /// √2·cos(π/8) and √2·sin(π/8) bring.
    @inline(always)
    private static func butterfly(
        _ x0: Quad,
        _ x1: Quad,
        _ x2: Quad,
        _ x3: Quad
    ) -> (even0: Quad, odd1: Quad, even2: Quad, odd3: Quad) {
        let outerSum = x0 &+ x3
        let innerSum = x1 &+ x2
        let outer = x0 &- x3
        let inner = x1 &- x2
        return (
            outerSum &+ innerSum,
            outer &* 21407 &+ inner &* 8867,
            outerSum &- innerSum,
            outer &* 8867 &- inner &* 21407
        )
    }

    /// The sum of the magnitudes of a residual's Hadamard transform, which is four times the
    /// orthonormal one, without the constant part, and the magnitude of that part.
    ///
    /// It tells about how many bits a residual takes, for a fraction of the time of the DCT. All
    /// 16 bits suffice: the transform makes the root of the sum of squares at most 4 * 4 * 255,
    /// and the sum of 16 magnitudes at most four times as large.
    @inline(always)
    static func hadamardMagnitudes(_ residual: SIMD16<Int16>) -> (sum: Int, constant: Int) {
        @inline(always) func pass(_ x: SIMD16<Int16>) -> SIMD16<Int16> {
            // Sums and differences of the halves, then of the quarters.
            let sum = x.lowHalf &+ x.highHalf
            let difference = x.lowHalf &- x.highHalf
            let upper = SIMD8(lowHalf: sum.lowHalf, highHalf: difference.lowHalf)
            let lower = SIMD8(lowHalf: sum.highHalf, highHalf: difference.highHalf)
            return SIMD16(lowHalf: upper &+ lower, highHalf: upper &- lower)
        }
        let columns = pass(residual).columns
        let magnitudes = pass(SIMD16(rows: columns.0, columns.1, columns.2, columns.3)).magnitudes
        let constant = Int(magnitudes[0])
        return (Int(magnitudes.laneSum) &- constant, constant)
    }

    /// Adds the inverse DCT of `coefficients` to a prediction, section 14.4.
    @inline(always)
    static func reconstruct(_ coefficients: CoefficientBlock, over prediction: PixelBlock) -> PixelBlock {
        let r = SIMD16<Int32>(converting: coefficients).rows
        let first = inverse(r.0, r.1, r.2, r.3)
        let c = SIMD16(rows: first.0, first.1, first.2, first.3).columns
        let second = inverse(c.0, c.1, c.2, c.3)
        let t = SIMD16(rows: second.0, second.1, second.2, second.3).columns
        let residual = (SIMD16(rows: t.0, t.1, t.2, t.3) &+ 4) &>> 3
        return (SIMD16<Int32>(converting: prediction) &+ residual).clampedToPixels
    }

    @inline(always)
    private static func inverse(
        _ i0: Quad,
        _ i1: Quad,
        _ i2: Quad,
        _ i3: Quad
    ) -> (Quad, Quad, Quad, Quad) {
        // 20091 and 35468 are √2·cos(π/8) - 1 and √2·sin(π/8) with 16 fraction bits.
        let a = i0 &+ i2
        let b = i0 &- i2
        let c = ((i1 &* 35468) &>> 16) &- (i3 &+ ((i3 &* 20091) &>> 16))
        let d = (i1 &+ ((i1 &* 20091) &>> 16)) &+ ((i3 &* 35468) &>> 16)
        return (a &+ d, b &+ c, b &- c, a &- d)
    }

    /// Transforms the DC coefficients of the 16 luma blocks of a macroblock once more.
    static func forwardWalshHadamard(_ values: CoefficientBlock) -> CoefficientBlock {
        CoefficientBlock(converting: (walshHadamard(values) &+ 1) &>> 1)
    }

    /// Returns the DC coefficients of the 16 luma blocks, section 14.3.
    static func inverseWalshHadamard(_ coefficients: CoefficientBlock) -> CoefficientBlock {
        CoefficientBlock(converting: (walshHadamard(coefficients) &+ 3) &>> 3)
    }

    /// The transform's matrix is symmetric up to the order of its rows, which this keeps, so both
    /// directions differ only in their scale.
    @inline(always)
    private static func walshHadamard(_ values: CoefficientBlock) -> SIMD16<Int32> {
        @inline(always) func pass(_ x: (Quad, Quad, Quad, Quad)) -> SIMD16<Int32> {
            let a = x.0 &+ x.3
            let b = x.1 &+ x.2
            let c = x.1 &- x.2
            let d = x.0 &- x.3
            return SIMD16(rows: a &+ b, c &+ d, a &- b, d &- c)
        }
        let first = pass(SIMD16<Int32>(converting: values).rows)
        let second = pass(first.columns).columns
        return SIMD16(rows: second.0, second.1, second.2, second.3)
    }
}
