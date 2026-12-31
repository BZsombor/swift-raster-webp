/// The 16 pixels of a 4x4 block, row by row. VP8 predicts, transforms and stores images in such
/// blocks, and as vector values they need no buffers and no bounds checks.
typealias PixelBlock = SIMD16<UInt8>

/// The 16 coefficients or quantized levels of a block.
typealias CoefficientBlock = SIMD16<Int16>

/// Four neighboring pixels: one side of a block.
typealias PixelEdge = SIMD4<UInt8>

extension SIMD4 where Scalar == UInt8 {
    @inline(always)
    var pixelSum: Int { Int(self[0]) &+ Int(self[1]) &+ Int(self[2]) &+ Int(self[3]) }
}

extension SIMD16 {
    /// Joins four rows.
    @inline(always)
    init(rows r0: SIMD4<Scalar>, _ r1: SIMD4<Scalar>, _ r2: SIMD4<Scalar>, _ r3: SIMD4<Scalar>) {
        self.init(lowHalf: SIMD8(lowHalf: r0, highHalf: r1), highHalf: SIMD8(lowHalf: r2, highHalf: r3))
    }

    @inline(always)
    var rows: (SIMD4<Scalar>, SIMD4<Scalar>, SIMD4<Scalar>, SIMD4<Scalar>) {
        (lowHalf.lowHalf, lowHalf.highHalf, highHalf.lowHalf, highHalf.highHalf)
    }

    @inline(always)
    var columns: (SIMD4<Scalar>, SIMD4<Scalar>, SIMD4<Scalar>, SIMD4<Scalar>) {
        (evenHalf.evenHalf, oddHalf.evenHalf, evenHalf.oddHalf, oddHalf.oddHalf)
    }

    @inline(always)
    var bottomRow: SIMD4<Scalar> { highHalf.highHalf }

    @inline(always)
    var rightColumn: SIMD4<Scalar> { oddHalf.oddHalf }
}

extension SIMD16 where Scalar == UInt8 {
    /// The differences between these pixels and their prediction.
    @inline(always)
    func residual(from prediction: PixelBlock) -> SIMD16<Int16> {
        SIMD16<Int16>(truncatingIfNeeded: self) &- SIMD16<Int16>(truncatingIfNeeded: prediction)
    }

    /// The sum of the squared differences to other pixels.
    @inline(always)
    func squaredError(to other: PixelBlock) -> Int {
        let difference = SIMD16<Int32>(truncatingIfNeeded: residual(from: other))
        return Int((difference &* difference).laneSum)
    }
}

extension SIMD16 where Scalar == Int16 {
    @inline(always)
    var magnitudes: Self {
        let sign = self &>> 15
        return (self ^ sign) &- sign
    }

    @inline(always)
    var laneSum: Int32 {
        SIMD16<Int32>(truncatingIfNeeded: self).laneSum
    }
}

extension SIMD16 where Scalar == Int32 {
    @inline(always)
    var laneSum: Int32 {
        let eight = lowHalf &+ highHalf
        let four = eight.lowHalf &+ eight.highHalf
        return four[0] &+ four[1] &+ four[2] &+ four[3]
    }

    /// Each lane limited to the range from 0 to 255. The sign masks avoid `SIMDMask`, which
    /// compiles poorly.
    @inline(always)
    var clampedToPixels: PixelBlock {
        let positive = self & ~(self &>> 31)
        let excess = positive &- 255
        return PixelBlock(truncatingIfNeeded: 255 &+ (excess & (excess &>> 31)))
    }
}

extension SIMD16 where Scalar == Int16 {
    /// These raster-order values in the order in which VP8 codes them, section 13.
    // swift-format-ignore
    @inline(always)
    var inCodingOrder: Self {
        let v = self
        return Self(
            v[0], v[1], v[4], v[8], v[5], v[2], v[3], v[6],
            v[9], v[12], v[13], v[10], v[7], v[11], v[14], v[15]
        )
    }

    /// These coding-order values in raster order.
    // swift-format-ignore
    @inline(always)
    var inRasterOrder: Self {
        let v = self
        return Self(
            v[0], v[1], v[5], v[6], v[2], v[4], v[7], v[12],
            v[3], v[8], v[11], v[13], v[9], v[10], v[14], v[15]
        )
    }

    /// The number of values up to the last one that is not zero.
    @inline(always)
    var significantCount: Int {
        // The sign of `v | -v` tells whether a value is not zero. One bit for each of them:
        let signs = SIMD16<UInt16>(truncatingIfNeeded: (self | (0 &- self)) &>> 15)
        let bits = signs & SIMD16<UInt16>(1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768)
        let eight = bits.lowHalf | bits.highHalf
        let four = eight.lowHalf | eight.highHalf
        return 16 &- (four[0] | four[1] | four[2] | four[3]).leadingZeroBitCount
    }
}
