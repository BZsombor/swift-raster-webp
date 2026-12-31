/// The prediction modes of whole macroblocks, for luma and chroma. RFC 6386, section 8.2.
enum MacroblockMode: Int, CaseIterable {
    case dc = 0
    case vertical = 1
    case horizontal = 2
    case trueMotion = 3

    /// The subblock mode that stands for this mode in the contexts of neighboring subblocks,
    /// section 11.3.
    var contextSubblockMode: UInt8 {
        switch self {
        case .dc: 0
        case .trueMotion: 1
        case .vertical: 2
        case .horizontal: 3
        }
    }
}

/// The predictions of RFC 6386, section 12, one 4x4 block at a time.
enum IntraPrediction {
    /// The number of modes of 4x4 luma subblocks, numbered as in section 11.2.
    static var subblockModeCount: Int { 10 }

    /// Predicts one 4x4 block of a macroblock from the macroblock's edges.
    ///
    /// - Parameters:
    ///   - above: The four pixels above the macroblock in the columns of the block.
    ///   - left: The four pixels to the left of the macroblock in the rows of the block.
    ///   - corner: The pixel above and to the left of the macroblock.
    ///   - average: The macroblock's value of the DC mode.
    @inline(always)
    static func macroblockTile(
        _ mode: MacroblockMode,
        above: PixelEdge,
        left: PixelEdge,
        corner: UInt8,
        average: UInt8
    ) -> PixelBlock {
        switch mode {
        case .dc: PixelBlock(repeating: average)
        case .vertical: PixelBlock(rows: above, above, above, above)
        case .horizontal: repeatedColumn(left)
        case .trueMotion: trueMotion(above: above, left: left, corner: corner)
        }
    }

    /// The DC mode's value. Only edges inside the frame count, section 12.2.
    ///
    /// - Parameters:
    ///   - aboveSum: The sum of the pixels above, or `nil` in the top row.
    ///   - leftSum: The sum of the pixels to the left, or `nil` in the left column.
    ///   - size: The width of the macroblock in this plane.
    static func average(aboveSum: Int?, leftSum: Int?, size: Int) -> UInt8 {
        switch (aboveSum, leftSum) {
        case (let above?, let left?): UInt8((above + left + size) / (2 * size))
        case (let sum?, nil), (nil, let sum?): UInt8((sum + size / 2) / size)
        case (nil, nil): 128
        }
    }

    @inline(always)
    private static func repeatedColumn(_ left: PixelEdge) -> PixelBlock {
        PixelBlock(
            rows: PixelEdge(repeating: left[0]),
            PixelEdge(repeating: left[1]),
            PixelEdge(repeating: left[2]),
            PixelEdge(repeating: left[3])
        )
    }

    @inline(always)
    private static func trueMotion(above: PixelEdge, left: PixelEdge, corner: UInt8) -> PixelBlock {
        let columns = SIMD16<Int32>(truncatingIfNeeded: PixelBlock(rows: above, above, above, above))
        let rows = SIMD16<Int32>(truncatingIfNeeded: repeatedColumn(left))
        return (columns &+ rows &- Int32(corner)).clampedToPixels
    }

    /// The edges of a 4x4 subblock and their averages, from which every subblock mode of
    /// section 12.3 picks its pixels.
    struct SubblockEdges {
        private let above: PixelEdge
        private let left: PixelEdge
        private let corner: UInt8

        /// The edge from the bottom of the left side over the corner to the end of the pixels
        /// above and to the right: L3...L0, the corner, A0...A7, and A7 again.
        private let edge: PixelBlock

        /// The rounded averages of each edge pixel with the next one.
        private let pairs: PixelBlock

        /// The averages of each edge pixel, counted twice, with both neighbors.
        private let triples: PixelBlock

        // swift-format-ignore
        @inline(always)
        init(above: PixelEdge, aboveRight: PixelEdge, left: PixelEdge, corner: UInt8) {
            self.above = above
            self.left = left
            self.corner = corner
            let e = PixelBlock(
                left[3], left[2], left[1], left[0], corner, above[0], above[1], above[2],
                above[3], aboveRight[0], aboveRight[1], aboveRight[2],
                aboveRight[3], aboveRight[3], aboveRight[3], aboveRight[3]
            )
            edge = e
            let previous = PixelBlock(
                e[0], e[0], e[1], e[2], e[3], e[4], e[5], e[6], e[7], e[8], e[9], e[10], e[11], e[12], e[13], e[14]
            )
            let next = PixelBlock(
                e[1], e[2], e[3], e[4], e[5], e[6], e[7], e[8], e[9], e[10], e[11], e[12], e[13], e[14], e[15], e[15]
            )
            let wide = SIMD16<UInt16>(truncatingIfNeeded: e)
            let sum = wide &+ SIMD16<UInt16>(truncatingIfNeeded: next)
            pairs = PixelBlock(truncatingIfNeeded: (sum &+ 1) &>> 1)
            triples = PixelBlock(
                truncatingIfNeeded: (sum &+ wide &+ SIMD16<UInt16>(truncatingIfNeeded: previous) &+ 2) &>> 2
            )
        }

        /// Predicts the subblock with the mode of this number.
        // swift-format-ignore
        @inline(always)
        func prediction(_ mode: Int) -> PixelBlock {
            let p = pairs
            let t = triples
            switch mode {
            case 0:
                // DC.
                let sum = SIMD8<UInt16>(truncatingIfNeeded: SIMD8(lowHalf: above, highHalf: left)).wrappedSum()
                return PixelBlock(repeating: UInt8(truncatingIfNeeded: (sum &+ 4) &>> 3))
            case 1:
                return IntraPrediction.trueMotion(above: above, left: left, corner: corner)
            case 2:
                // Vertical.
                let row = PixelEdge(t[5], t[6], t[7], t[8])
                return PixelBlock(rows: row, row, row, row)
            case 3:
                // Horizontal.
                return IntraPrediction.repeatedColumn(PixelEdge(t[3], t[2], t[1], t[0]))
            case 4:
                // Left down.
                return PixelBlock(
                    t[6], t[7], t[8], t[9], t[7], t[8], t[9], t[10],
                    t[8], t[9], t[10], t[11], t[9], t[10], t[11], t[12]
                )
            case 5:
                // Right down.
                return PixelBlock(
                    t[4], t[5], t[6], t[7], t[3], t[4], t[5], t[6],
                    t[2], t[3], t[4], t[5], t[1], t[2], t[3], t[4]
                )
            case 6:
                // Vertical right.
                return PixelBlock(
                    p[4], p[5], p[6], p[7], t[4], t[5], t[6], t[7],
                    t[3], p[4], p[5], p[6], t[2], t[4], t[5], t[6]
                )
            case 7:
                // Vertical left.
                return PixelBlock(
                    p[5], p[6], p[7], p[8], t[6], t[7], t[8], t[9],
                    p[6], p[7], p[8], t[10], t[7], t[8], t[9], t[11]
                )
            case 8:
                // Horizontal down.
                return PixelBlock(
                    p[3], t[4], t[5], t[6], p[2], t[3], p[3], t[4],
                    p[1], t[2], p[2], t[3], p[0], t[1], p[1], t[2]
                )
            default:
                // Horizontal up.
                let last = edge[0]
                return PixelBlock(
                    p[2], t[2], p[1], t[1], p[1], t[1], p[0], t[0],
                    p[0], t[0], last, last, last, last, last, last
                )
            }
        }
    }
}
