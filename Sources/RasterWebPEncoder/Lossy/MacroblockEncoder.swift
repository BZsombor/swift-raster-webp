internal import RasterWebPCore

/// Chooses the prediction modes and the levels of macroblocks, from left to right and from top to
/// bottom.
///
/// A choice is good if its distortion and its size are small together: the encoder compares
/// `distortion + lambda * bits`. Predictions start from the pixels that a decoder will have, so
/// the encoder reconstructs every macroblock too. The loop filter does not matter for that,
/// because key frames predict from unfiltered pixels.
struct MacroblockEncoder {
    /// What the encoder tries, see ``LossyEncoder/Configuration``.
    struct Effort {
        /// How many of the subblock modes with the smallest residuals are tried completely, up to 4.
        let subblockCandidates: Int

        /// Whether levels are chosen for the best balance of distortion and size.
        let optimizesLevels: Bool

        /// How much more the bits of subblock modes cost, to keep the first partition small, or
        /// `nil` to predict every macroblock with the DC mode.
        let modePrice: Int?
    }

    private let effort: Effort
    private let columnCount: Int
    private let costs = TokenCosts(probabilities: VP8Tables.defaultCoefficientProbabilities)

    // The pixels, modes and nonzero blocks above the current macroblock and to its left.
    private(set) var lumaAbove: [PixelEdge]
    private(set) var chromaAbove: [PixelEdge]
    private var lumaLeft = [PixelEdge](repeating: Self.leftBorder, count: 4)
    private var chromaLeft = [PixelEdge](repeating: Self.leftBorder, count: 4)
    /// The pixels above and to the left of the macroblock in Y, U and V.
    private var corners: [UInt8] = [127, 127, 127]
    private var modesAbove: [SIMD4<UInt8>]
    private var modesLeft = SIMD4<UInt8>(repeating: 0)
    /// The bits are assigned as in ``MacroblockReader``.
    private var nonzeroAbove: [UInt16]
    private var nonzeroLeft: UInt16 = 0
    /// The errors of the average colors in the blocks above and to the left, two for U and two for
    /// V, see ``encodeChroma(_:column:row:quantizer:costs:scratch:)``.
    private var chromaErrorsAbove: [SIMD4<Int16>]
    private var chromaErrorsLeft = SIMD4<Int16>(repeating: 0)

    /// The values that stand for the pixels outside of the frame, section 12.2.
    private static var aboveBorder: PixelEdge { PixelEdge(repeating: 127) }
    private static var leftBorder: PixelEdge { PixelEdge(repeating: 129) }

    init(columnCount: Int, effort: Effort) {
        self.columnCount = columnCount
        self.effort = effort
        lumaAbove = [PixelEdge](repeating: Self.aboveBorder, count: 4 * columnCount)
        chromaAbove = [PixelEdge](repeating: Self.aboveBorder, count: 4 * columnCount)
        modesAbove = [SIMD4<UInt8>](repeating: SIMD4(repeating: 0), count: columnCount)
        nonzeroAbove = [UInt16](repeating: 0, count: columnCount)
        chromaErrorsAbove = [SIMD4<Int16>](repeating: SIMD4(repeating: 0), count: columnCount)
    }

    /// Prepares for the first macroblock of a row.
    private mutating func startRow(_ row: Int) {
        for index in 0..<4 {
            lumaLeft[index] = Self.leftBorder
            chromaLeft[index] = Self.leftBorder
        }
        modesLeft = SIMD4(repeating: 0)
        nonzeroLeft = 0
        chromaErrorsLeft = SIMD4(repeating: 0)
        for plane in 0..<3 {
            corners[plane] = row == 0 ? 127 : 129
        }
    }

    /// Encodes a row of macroblocks and appends it to `store`.
    mutating func encode(
        _ source: MacroblockRow,
        row: Int,
        segments: [UInt8],
        quantizers: [SegmentQuantizer],
        into store: inout MacroblockStore
    ) {
        startRow(row)
        var scratch = Scratch()
        costs.table.withElementSpan { costs in
            SubblockModeCosts.table.withElementSpan { modeCosts in
                source.blocks.withElementSpan { blocks in
                    for column in 0..<columnCount {
                        let segment = Int(segments[column])
                        let start = column &* MacroblockRow.blocksPerMacroblock
                        encodeMacroblock(
                            blocks.extracting(start..<(start &+ MacroblockRow.blocksPerMacroblock)),
                            column: column,
                            row: row,
                            segment: segment,
                            quantizer: quantizers[segment],
                            costs: costs,
                            modeCosts: modeCosts,
                            scratch: &scratch,
                            into: &store
                        )
                    }
                }
            }
        }
    }

    /// The blocks of a macroblock with one choice of modes.
    private struct Candidate {
        /// The levels in coding order. A second-order block follows the 16 luma blocks.
        var levels: [CoefficientBlock]
        var pixels: [PixelBlock]
        var nonzeroAbove: UInt16 = 0
        var nonzeroLeft: UInt16 = 0

        init(levelCount: Int, blockCount: Int) {
            levels = [CoefficientBlock](repeating: CoefficientBlock(repeating: 0), count: levelCount)
            pixels = [PixelBlock](repeating: PixelBlock(repeating: 0), count: blockCount)
        }
    }

    /// Working memory that all macroblocks of a row share.
    private struct Scratch {
        var whole = Candidate(levelCount: 17, blockCount: 16)
        var subblocks = Candidate(levelCount: 16, blockCount: 16)
        var chroma = Candidate(levelCount: 8, blockCount: 8)
        var coefficients = [CoefficientBlock](repeating: CoefficientBlock(repeating: 0), count: 16)
        var choices = [SIMD4<Int16>](repeating: SIMD4(repeating: 0), count: 16)
    }

    private mutating func encodeMacroblock(
        _ source: Span<PixelBlock>,
        column: Int,
        row: Int,
        segment: Int,
        quantizer: SegmentQuantizer,
        costs: Span<UInt16>,
        modeCosts: Span<UInt16>,
        scratch: inout Scratch,
        into store: inout MacroblockStore
    ) {
        let whole = encodeWholeLuma(
            source,
            column: column,
            row: row,
            quantizer: quantizer,
            costs: costs,
            scratch: &scratch
        )
        let subblockModes = encodeSubblocks(
            source,
            column: column,
            row: row,
            quantizer: quantizer,
            limit: whole.cost,
            costs: costs,
            modeCosts: modeCosts,
            scratch: &scratch
        )
        let chromaMode = encodeChroma(
            source,
            column: column,
            row: row,
            quantizer: quantizer,
            costs: costs,
            scratch: &scratch
        )

        // The second-order bits only change when there is such a block.
        let secondOrder: UInt16 = 1 << 8
        if subblockModes != nil {
            nonzeroAbove[column] =
                nonzeroAbove[column] & secondOrder | scratch.subblocks.nonzeroAbove | scratch.chroma.nonzeroAbove
            nonzeroLeft = nonzeroLeft & secondOrder | scratch.subblocks.nonzeroLeft | scratch.chroma.nonzeroLeft
        } else {
            nonzeroAbove[column] = scratch.whole.nonzeroAbove | scratch.chroma.nonzeroAbove
            nonzeroLeft = scratch.whole.nonzeroLeft | scratch.chroma.nonzeroLeft
        }

        append(
            scratch,
            lumaMode: whole.mode,
            subblockModes: subblockModes,
            chromaMode: chromaMode,
            segment: segment,
            to: &store
        )
        updateEdges(scratch, column: column, usesSubblocks: subblockModes != nil)
        let modes = subblockModes ?? SIMD16(repeating: whole.mode.contextSubblockMode)
        modesAbove[column] = modes.bottomRow
        modesLeft = modes.rightColumn
    }

    private func append(
        _ scratch: Scratch,
        lumaMode: MacroblockMode,
        subblockModes: SIMD16<UInt8>?,
        chromaMode: MacroblockMode,
        segment: Int,
        to store: inout MacroblockStore
    ) {
        func isEmpty(_ levels: [CoefficientBlock]) -> Bool {
            levels.allSatisfy { $0.significantCount == 0 }
        }
        let luma = subblockModes == nil ? scratch.whole.levels : scratch.subblocks.levels
        let isEmpty = isEmpty(luma) && isEmpty(scratch.chroma.levels)
        store.append(
            lumaMode: lumaMode,
            subblockModes: subblockModes,
            chromaMode: chromaMode,
            segment: segment,
            isEmpty: isEmpty
        )
        guard !isEmpty else { return }
        if subblockModes == nil {
            store.appendLevels(luma[16], first: 0)
        }
        for block in 0..<16 {
            store.appendLevels(luma[block], first: subblockModes == nil ? 1 : 0)
        }
        for levels in scratch.chroma.levels {
            store.appendLevels(levels, first: 0)
        }
    }

    /// Keeps the bottom and right pixels for the macroblocks below and to the right.
    private mutating func updateEdges(_ scratch: Scratch, column: Int, usesSubblocks: Bool) {
        let luma = usesSubblocks ? scratch.subblocks.pixels : scratch.whole.pixels
        let chroma = scratch.chroma.pixels
        let base = 4 * column
        corners[0] = lumaAbove[base + 3][3]
        corners[1] = chromaAbove[base + 1][3]
        corners[2] = chromaAbove[base + 3][3]
        for index in 0..<4 {
            lumaAbove[base + index] = luma[12 + index].bottomRow
            lumaLeft[index] = luma[4 * index + 3].rightColumn
            // Indexes 0 and 1 are U, and 2 and 3 are V.
            let plane = index / 2 * 4
            chromaAbove[base + index] = chroma[plane + 2 + index % 2].bottomRow
            chromaLeft[index] = chroma[plane + index % 2 * 2 + 1].rightColumn
        }
    }

    /// Finds the levels of a block. `coefficients` and the result are in coding order.
    @inline(always)
    private func levels(
        _ coefficients: CoefficientBlock,
        quantizer: BlockQuantizer,
        type: Int,
        first: Int,
        context: Int,
        distortionShift: Int64,
        lambda: Int64,
        costs: Span<UInt16>,
        choices: inout [SIMD4<Int16>]
    ) -> CoefficientBlock {
        guard effort.optimizesLevels else {
            return quantizer.quantize(coefficients)
        }
        return choices.withMutableElementSpan {
            quantizer.optimize(
                coefficients,
                type: type,
                first: first,
                context: context,
                distortionShift: distortionShift,
                lambda: lambda,
                costs: costs,
                choices: &$0
            )
        }
    }

    // MARK: - Luma with one mode

    /// Encodes the luma with the best mode for the whole macroblock into `scratch.whole`.
    private func encodeWholeLuma(
        _ source: Span<PixelBlock>,
        column: Int,
        row: Int,
        quantizer: SegmentQuantizer,
        costs: Span<UInt16>,
        scratch: inout Scratch
    ) -> (mode: MacroblockMode, cost: Int64) {
        let base = 4 * column
        let corner = corners[0]
        var aboveSum = 0
        var leftSum = 0
        for index in 0..<4 {
            aboveSum += lumaAbove[base + index].pixelSum
            leftSum += lumaLeft[index].pixelSum
        }
        let average = IntraPrediction.average(
            aboveSum: row > 0 ? aboveSum : nil,
            leftSum: column > 0 ? leftSum : nil,
            size: 16
        )
        @inline(always) func tile(_ mode: MacroblockMode, _ block: Int) -> PixelBlock {
            IntraPrediction.macroblockTile(
                mode,
                above: lumaAbove[base &+ block & 3],
                left: lumaLeft[block &>> 2],
                corner: corner,
                average: average
            )
        }

        // The mode with the smallest coefficients. The DC coefficients of the blocks count less,
        // because the second-order transform makes them smaller.
        var best = (mode: MacroblockMode.dc, score: Int.max)
        for mode in effort.modePrice == nil ? [.dc] : MacroblockMode.allCases {
            var score = 0
            for block in 0..<16 {
                let magnitudes = BlockTransforms.hadamardMagnitudes(source[block].residual(from: tile(mode, block)))
                score &+= 3 &* magnitudes.sum &+ magnitudes.constant
            }
            if score < best.score {
                best = (mode, score)
            }
        }
        let mode = best.mode

        var averages = CoefficientBlock(repeating: 0)
        for block in 0..<16 {
            let coefficients = BlockTransforms.forwardDCT(source[block].residual(from: tile(mode, block)))
            averages[block] = coefficients[0]
            scratch.coefficients[block] = coefficients
        }
        var above = nonzeroAbove[column]
        var left = nonzeroLeft
        let context = Self.context(above: above, left: left, aboveBit: 8, leftBit: 8)
        let secondOrder = levels(
            BlockTransforms.forwardWalshHadamard(averages).inCodingOrder,
            quantizer: quantizer.secondOrder,
            type: 1,
            first: 0,
            context: context,
            distortionShift: 12,
            lambda: quantizer.levelLambda,
            costs: costs,
            choices: &scratch.choices
        )
        scratch.whole.levels[16] = secondOrder
        above = above & 0xFF | (secondOrder.significantCount > 0 ? 1 << 8 : 0)
        left = left & 0xFF | (secondOrder.significantCount > 0 ? 1 << 8 : 0)
        let decodedAverages = BlockTransforms.inverseWalshHadamard(
            quantizer.secondOrder.dequantize(secondOrder).inRasterOrder
        )

        var cost = mode.lumaCost &+ TokenCosts.cost(secondOrder, type: 1, first: 0, context: context, table: costs)
        var error = 0
        for block in 0..<16 {
            var coefficients = scratch.coefficients[block].inCodingOrder
            coefficients[0] = 0
            let context = Self.context(above: above, left: left, aboveBit: block & 3, leftBit: block &>> 2)
            let levels = levels(
                coefficients,
                quantizer: quantizer.luma,
                type: 0,
                first: 1,
                context: context,
                distortionShift: 14,
                lambda: quantizer.levelLambda,
                costs: costs,
                choices: &scratch.choices
            )
            cost &+= TokenCosts.cost(levels, type: 0, first: 1, context: context, table: costs)
            Self.setNonzero(
                levels.significantCount > 0,
                above: &above,
                left: &left,
                aboveBit: block & 3,
                leftBit: block &>> 2
            )
            var decoded = quantizer.luma.dequantize(levels).inRasterOrder
            decoded[0] = decodedAverages[block]
            let pixels = BlockTransforms.reconstruct(decoded, over: tile(mode, block))
            error &+= source[block].squaredError(to: pixels)
            scratch.whole.levels[block] = levels
            scratch.whole.pixels[block] = pixels
        }
        scratch.whole.nonzeroAbove = above & 0x10F
        scratch.whole.nonzeroLeft = left & 0x10F
        return (mode, Int64(error) &<< 16 &+ quantizer.lambda &* Int64(cost))
    }

    // MARK: - Luma with subblock modes

    /// Encodes the luma with a mode for each 4x4 block into `scratch.subblocks`.
    ///
    /// - Returns: The modes, or `nil` as soon as the cost exceeds `limit`.
    private func encodeSubblocks(
        _ source: Span<PixelBlock>,
        column: Int,
        row: Int,
        quantizer: SegmentQuantizer,
        limit: Int64,
        costs: Span<UInt16>,
        modeCosts: Span<UInt16>,
        scratch: inout Scratch
    ) -> SIMD16<UInt8>? {
        guard let modePrice = effort.modePrice else { return nil }
        let candidateCount = effort.subblockCandidates
        let base = 4 * column
        // Every row of blocks uses the pixels above the macroblock to the right, because the
        // ones next to it are not decoded yet, section 12.3.
        let aboveRight =
            column + 1 < columnCount
            ? lumaAbove[base + 4]
            : row == 0 ? Self.aboveBorder : PixelEdge(repeating: lumaAbove[base + 3][3])

        var modes = SIMD16<UInt8>(repeating: 0)
        var above = nonzeroAbove[column]
        var left = nonzeroLeft
        var total = quantizer.lambda &* Int64(MacroblockMode.subblockModesCost)
        for block in 0..<16 {
            let x = block & 3
            let y = block &>> 2
            let edges = IntraPrediction.SubblockEdges(
                above: y == 0 ? lumaAbove[base &+ x] : scratch.subblocks.pixels[block &- 4].bottomRow,
                aboveRight: x == 3
                    ? aboveRight
                    : y == 0 ? lumaAbove[base &+ x &+ 1] : scratch.subblocks.pixels[block &- 3].bottomRow,
                left: x == 0 ? lumaLeft[y] : scratch.subblocks.pixels[block &- 1].rightColumn,
                corner: y == 0
                    ? (x == 0 ? corners[0] : lumaAbove[base &+ x &- 1][3])
                    : (x == 0 ? lumaLeft[y &- 1][3] : scratch.subblocks.pixels[block &- 5][15])
            )
            let modeAbove = Int(y == 0 ? modesAbove[column][x] : modes[block &- 4])
            let modeLeft = Int(x == 0 ? modesLeft[y] : modes[block &- 1])
            let modeGroup = SubblockModeCosts.group(above: modeAbove, left: modeLeft)

            // At the borders of the image, the horizontal and the vertical mode mix the constant
            // pixels outside of it into the first row or column. This would show as a faint line
            // where a frame of an animation ends. The TrueMotion mode predicts the same without it.
            let skippedMode = row == 0 && y == 0 ? 3 : column == 0 && x == 0 ? 2 : -1

            // Rank the modes by the size of their residuals and the cost of the mode.
            var candidates = SIMD4<Int64>(repeating: .max)
            var candidateModes = SIMD4<Int32>(repeating: 0)
            for mode in 0..<IntraPrediction.subblockModeCount where mode != skippedMode {
                let prediction = edges.prediction(mode)
                let magnitudes = BlockTransforms.hadamardMagnitudes(source[block].residual(from: prediction))
                let modeCost = Int(modeCosts[modeGroup &+ mode]) &* modePrice
                let score = quantizer.score(magnitudes: magnitudes.sum &+ magnitudes.constant, bits: modeCost)
                // Insert it if it is among the best ones so far.
                var place = candidateCount
                while place > 0, score < candidates[place &- 1] {
                    place &-= 1
                    if place &+ 1 < candidateCount {
                        candidates[place &+ 1] = candidates[place]
                        candidateModes[place &+ 1] = candidateModes[place]
                    }
                }
                if place < candidateCount {
                    candidates[place] = score
                    candidateModes[place] = Int32(truncatingIfNeeded: mode)
                }
            }

            let context = Self.context(above: above, left: left, aboveBit: x, leftBit: y)
            var best = (cost: Int64.max, mode: 0)
            for candidate in 0..<candidateCount {
                let mode = Int(candidateModes[candidate])
                let prediction = edges.prediction(mode)
                let levels = levels(
                    BlockTransforms.forwardDCT(source[block].residual(from: prediction)).inCodingOrder,
                    quantizer: quantizer.luma,
                    type: 3,
                    first: 0,
                    context: context,
                    distortionShift: 14,
                    lambda: quantizer.levelLambda,
                    costs: costs,
                    choices: &scratch.choices
                )
                let pixels = BlockTransforms.reconstruct(
                    quantizer.luma.dequantize(levels).inRasterOrder,
                    over: prediction
                )
                let bits =
                    Int(modeCosts[modeGroup &+ mode]) &* modePrice
                    &+ TokenCosts.cost(levels, type: 3, first: 0, context: context, table: costs)
                let cost = Int64(source[block].squaredError(to: pixels)) &<< 16 &+ quantizer.lambda &* Int64(bits)
                if cost < best.cost {
                    best = (cost, mode)
                    scratch.subblocks.levels[block] = levels
                    scratch.subblocks.pixels[block] = pixels
                }
            }
            total &+= best.cost
            if total >= limit {
                return nil
            }
            modes[block] = UInt8(best.mode)
            Self.setNonzero(
                scratch.subblocks.levels[block].significantCount > 0,
                above: &above,
                left: &left,
                aboveBit: x,
                leftBit: y
            )
        }
        scratch.subblocks.nonzeroAbove = above & 0x0F
        scratch.subblocks.nonzeroLeft = left & 0x0F
        return modes
    }

    // MARK: - Chroma

    /// Encodes the chroma with its best mode into `scratch.chroma`.
    ///
    /// In a smooth area, the errors of neighboring blocks often have the same sign, and whole
    /// areas get a wrong tint. Every block therefore passes a quarter of the error of its average
    /// color on to the block on its right, and a quarter to the one below.
    private mutating func encodeChroma(
        _ source: Span<PixelBlock>,
        column: Int,
        row: Int,
        quantizer: SegmentQuantizer,
        costs: Span<UInt16>,
        scratch: inout Scratch
    ) -> MacroblockMode {
        let (chromaAbove, chromaLeft, corners) = (chromaAbove, chromaLeft, corners)
        let base = 4 * column
        func average(_ plane: Int) -> UInt8 {
            IntraPrediction.average(
                aboveSum: row > 0 ? chromaAbove[base + plane].pixelSum + chromaAbove[base + plane + 1].pixelSum : nil,
                leftSum: column > 0 ? chromaLeft[plane].pixelSum + chromaLeft[plane + 1].pixelSum : nil,
                size: 8
            )
        }
        let averages = (average(0), average(2))

        @inline(always) func tile(_ mode: MacroblockMode, _ block: Int) -> PixelBlock {
            let plane = block &>> 2
            return IntraPrediction.macroblockTile(
                mode,
                above: chromaAbove[base &+ 2 &* plane &+ block & 1],
                left: chromaLeft[2 &* plane &+ block &>> 1 & 1],
                corner: corners[1 &+ plane],
                average: plane == 0 ? averages.0 : averages.1
            )
        }

        var best = (mode: MacroblockMode.dc, score: Int64.max)
        for mode in effort.modePrice == nil ? [.dc] : MacroblockMode.allCases {
            var sum = 0
            for block in 0..<8 {
                let magnitudes = BlockTransforms.hadamardMagnitudes(
                    source[16 &+ block].residual(from: tile(mode, block))
                )
                sum &+= magnitudes.sum &+ magnitudes.constant
            }
            let score = quantizer.score(magnitudes: sum, bits: mode.chromaCost)
            if score < best.score {
                best = (mode, score)
            }
        }

        var above = nonzeroAbove[column]
        var left = nonzeroLeft
        var errorsAbove = chromaErrorsAbove[column]
        for block in 0..<8 {
            // The bits of U start at 4, and those of V at 6.
            let first = 4 &+ block &>> 2 &* 2
            let (x, y) = (block & 1, block &>> 1 & 1)
            let aboveBit = first &+ x
            let leftBit = first &+ y
            let prediction = tile(best.mode, block)
            var coefficients = BlockTransforms.forwardDCT(source[16 &+ block].residual(from: prediction)).inCodingOrder
            coefficients[0] &+= (errorsAbove[first &- 4 &+ x] &+ chromaErrorsLeft[first &- 4 &+ y]) / 4
            // A chroma pixel covers four pixels of the image, so its errors count twice as much.
            let levels = levels(
                coefficients,
                quantizer: quantizer.chroma,
                type: 2,
                first: 0,
                context: Self.context(above: above, left: left, aboveBit: aboveBit, leftBit: leftBit),
                distortionShift: 15,
                lambda: quantizer.levelLambda,
                costs: costs,
                choices: &scratch.choices
            )
            Self.setNonzero(
                levels.significantCount > 0,
                above: &above,
                left: &left,
                aboveBit: aboveBit,
                leftBit: leftBit
            )
            let decoded = quantizer.chroma.dequantize(levels)
            errorsAbove[first &- 4 &+ x] = coefficients[0] &- decoded[0]
            chromaErrorsLeft[first &- 4 &+ y] = coefficients[0] &- decoded[0]
            scratch.chroma.levels[block] = levels
            scratch.chroma.pixels[block] = BlockTransforms.reconstruct(decoded.inRasterOrder, over: prediction)
        }
        chromaErrorsAbove[column] = errorsAbove
        scratch.chroma.nonzeroAbove = above & 0xF0
        scratch.chroma.nonzeroLeft = left & 0xF0
        return best.mode
    }

    // MARK: - Contexts

    /// The context of a block, from the bits of its neighbors.
    @inline(always)
    private static func context(above: UInt16, left: UInt16, aboveBit: Int, leftBit: Int) -> Int {
        TokenCosts.firstContext(
            Int(above &>> UInt16(truncatingIfNeeded: aboveBit) & 1)
                &+ Int(left &>> UInt16(truncatingIfNeeded: leftBit) & 1)
        )
    }

    @inline(always)
    private static func setNonzero(
        _ isNonzero: Bool,
        above: inout UInt16,
        left: inout UInt16,
        aboveBit: Int,
        leftBit: Int
    ) {
        let bit: UInt16 = isNonzero ? 1 : 0
        let aboveShift = UInt16(truncatingIfNeeded: aboveBit)
        let leftShift = UInt16(truncatingIfNeeded: leftBit)
        above = above & ~(1 &<< aboveShift) | bit &<< aboveShift
        left = left & ~(1 &<< leftShift) | bit &<< leftShift
    }
}
