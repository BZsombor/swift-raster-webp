internal import RasterWebPCore

/// Writes a VP8 key frame from the modes and levels of its macroblocks. RFC 6386, sections 9
/// and 19.
struct FrameWriter {
    private let width: Int
    private let height: Int
    private let store: MacroblockStore
    private let segments: Segments
    private let skipsEmptyMacroblocks: Bool
    private let filterStrength: Int

    /// - Parameters:
    ///   - skipsEmptyMacroblocks: Whether a flag for each macroblock replaces levels that are all zero.
    ///   - filterStrength: The level of the loop filter grows by `filterStrength / 256` times the
    ///     step of the AC coefficients.
    init(
        width: Int,
        height: Int,
        store: MacroblockStore,
        segments: Segments,
        skipsEmptyMacroblocks: Bool,
        filterStrength: Int = 77
    ) {
        self.width = width
        self.height = height
        self.store = store
        self.segments = segments
        self.skipsEmptyMacroblocks = skipsEmptyMacroblocks
        self.filterStrength = filterStrength
    }

    private var columnCount: Int { (width + 15) / 16 }
    private var macroblockCount: Int { columnCount * ((height + 15) / 16) }

    /// Appends the frame to `file`. Returns `false` if the first partition is too large for the
    /// format, in which case the frame is not valid.
    func write(
        to file: inout [UInt8],
        maximumFirstPartitionSize: Int = LossyEncoder.maximumFirstPartitionSize
    ) -> Bool {
        let probabilities = TokenProbabilities(branches: countBranches())

        // The frame tag follows when the size of the first partition is known. Then come the start
        // code and the size of the frame.
        let tagOffset = file.count
        file += [0, 0, 0, 0x9D, 0x01, 0x2A]
        for size in [width, height] {
            file += [UInt8(truncatingIfNeeded: size), UInt8(size >> 8)]
        }

        let partitionOffset = file.count
        var encoder = BoolEncoder(appendingTo: consume file)
        writeHeader(probabilities, to: &encoder)
        writeModes(to: &encoder)
        file = encoder.finish()
        let partitionSize = file.count - partitionOffset
        guard partitionSize <= maximumFirstPartitionSize else { return false }
        // A key frame of version 0 that is shown.
        let tag = partitionSize << 5 | 1 << 4
        for index in 0..<3 {
            file[tagOffset + index] = UInt8(truncatingIfNeeded: tag >> (8 * index))
        }

        encoder = BoolEncoder(appendingTo: consume file)
        writeLevels(probabilities.values, to: &encoder)
        file = encoder.finish()
        return true
    }

    /// Counts how often each branch of the token trees is `false`, at even indexes, and `true`.
    private func countBranches() -> [UInt32] {
        var counts = [UInt32](repeating: 0, count: 2 * TokenTree.probabilityCount)
        counts.withMutableElementSpan { counts in
            forEachMacroblock { reader, modes, levels in
                if modes.isEmpty && skipsEmptyMacroblocks {
                    reader.skipLevels(of: modes)
                    return
                }
                reader.visitLevels(of: modes, in: levels) { index, bit in
                    counts[2 &* index &+ (bit ? 1 : 0)] &+= 1
                } extra: { _, _ in
                }
            }
        }
        return counts
    }

    private func writeLevels(_ probabilities: [UInt8], to encoder: inout BoolEncoder) {
        probabilities.withElementSpan { probabilities in
            forEachMacroblock { reader, modes, levels in
                if modes.isEmpty && skipsEmptyMacroblocks {
                    reader.skipLevels(of: modes)
                    return
                }
                reader.visitLevels(of: modes, in: levels) { index, bit in
                    encoder.write(bit, probability: UInt32(probabilities[index]))
                } extra: { probability, bit in
                    encoder.write(bit, probability: probability)
                }
            }
        }
    }

    @inline(always)
    private func forEachMacroblock(
        _ body: (inout MacroblockReader, MacroblockReader.Modes, Span<UInt8>) -> Void
    ) {
        var reader = MacroblockReader(columnCount: columnCount)
        store.modes.withElementSpan { modes in
            store.levels.withElementSpan { levels in
                for _ in 0..<macroblockCount {
                    let next = reader.nextModes(modes)
                    body(&reader, next, levels)
                    reader.advance()
                }
            }
        }
    }

    // MARK: - First partition

    private func writeHeader(_ probabilities: TokenProbabilities, to encoder: inout BoolEncoder) {
        // Color space and clamping type.
        encoder.write(0, count: 2)

        let filterLevels = segments.quantizerIndexes.map(filterLevel)
        let usesSegments = segments.quantizerIndexes.count > 1
        encoder.write(usesSegments ? 1 : 0, count: 1)
        if usesSegments {
            // The segments of the macroblocks and the data of the segments follow, the latter as
            // absolute values.
            encoder.write(0b111, count: 3)
            for (values, bitCount) in [(segments.quantizerIndexes, 7), (filterLevels, 6)] {
                for segment in 0..<4 {
                    encoder.writeOptional(segment < values.count ? values[segment] : 0, count: bitCount)
                }
            }
            for probability in segments.probabilities {
                encoder.write(1, count: 1)
                encoder.write(Int(probability), count: 8)
            }
        }

        // The normal loop filter, its level and its sharpness, without adjustments. The level is
        // zero only if no segment is filtered, because a decoder may skip the filter then.
        encoder.write(0, count: 1)
        encoder.write(filterLevels.max() ?? 0, count: 6)
        encoder.write(0, count: 3)
        encoder.write(0, count: 1)

        // One partition of levels.
        encoder.write(0, count: 2)

        // The quantizer index, without adjustments for the kinds of blocks.
        encoder.write(segments.quantizerIndexes[0], count: 7)
        encoder.write(0, count: 5)

        // The probabilities are not kept for later frames.
        encoder.write(0, count: 1)
        probabilities.writeUpdates(to: &encoder)

        encoder.write(skipsEmptyMacroblocks ? 1 : 0, count: 1)
        if skipsEmptyMacroblocks {
            encoder.write(Int(emptyProbability), count: 8)
        }
    }

    /// The probability that a macroblock is not empty.
    private var emptyProbability: UInt8 {
        UInt8(max(1, (macroblockCount - store.emptyCount) * 255 / macroblockCount))
    }

    /// The strength of the loop filter, which grows with the errors that the quantizer makes.
    private func filterLevel(quantizerIndex: Int) -> Int {
        min((Int(VP8Tables.acQuantizers[quantizerIndex]) * filterStrength + 128) >> 8, 63)
    }

    private func writeModes(to encoder: inout BoolEncoder) {
        let usesSegments = segments.quantizerIndexes.count > 1
        let segmentProbabilities = segments.probabilities.map { UInt32($0) }
        let subblockProbabilities = VP8Tables.keyFrameSubblockModeProbabilities
        var modesAbove = [SIMD4<UInt8>](repeating: SIMD4(repeating: 0), count: columnCount)
        var modesLeft = SIMD4<UInt8>(repeating: 0)
        var column = 0

        forEachMacroblock { _, modes, _ in
            if usesSegments {
                let isUpper = modes.segment >= 2
                encoder.write(isUpper, probability: segmentProbabilities[0])
                encoder.write(modes.segment & 1 == 1, probability: segmentProbabilities[isUpper ? 2 : 1])
            }
            if skipsEmptyMacroblocks {
                encoder.write(modes.isEmpty, probability: UInt32(emptyProbability))
            }

            ModeTree.visitLuma(modes.luma) { encoder.write($0, probability: $1) }
            let subblocks = modes.subblocks
            if modes.luma == nil {
                for block in 0..<16 {
                    let x = block & 3
                    let above = block < 4 ? modesAbove[column][x] : subblocks[block - 4]
                    let left = x == 0 ? modesLeft[block / 4] : subblocks[block - 1]
                    let base = ModeTree.subblockProbabilities(above: Int(above), left: Int(left))
                    ModeTree.visitSubblock(Int(subblocks[block])) { bit, node in
                        encoder.write(bit, probability: UInt32(subblockProbabilities[base + node]))
                    }
                }
            }
            ModeTree.visitChroma(modes.chroma) { encoder.write($0, probability: $1) }

            modesAbove[column] = subblocks.bottomRow
            modesLeft = subblocks.rightColumn
            column += 1
            if column == columnCount {
                column = 0
                modesLeft = SIMD4(repeating: 0)
            }
        }
    }
}

/// The probabilities of the token trees that suit an image best.
struct TokenProbabilities {
    let values: [UInt8]
    private let updates: [Bool]

    /// Replaces the default probabilities where that saves more bits than it costs.
    ///
    /// - Parameter branches: How often each branch is `false`, at even indexes, and `true`.
    init(branches: [UInt32]) {
        let table = BooleanCost.table
        let updateProbabilities = VP8Tables.coefficientUpdateProbabilities
        var values = VP8Tables.defaultCoefficientProbabilities
        var updates = [Bool](repeating: false, count: values.count)
        table.withElementSpan { table in
            for index in values.indices {
                let falseCount = Int64(branches[2 * index])
                let trueCount = Int64(branches[2 * index + 1])
                let count = falseCount + trueCount
                guard count > 0 else { continue }

                func cost(_ probability: Int) -> Int64 {
                    falseCount * Int64(BooleanCost.cost(false, probability: probability, table: table))
                        + trueCount * Int64(BooleanCost.cost(true, probability: probability, table: table))
                }
                func updateCost(_ bit: Bool) -> Int64 {
                    Int64(BooleanCost.cost(bit, probability: Int(updateProbabilities[index]), table: table))
                }
                let probability = Int(max(1, (falseCount * 255 + count / 2) / count))
                // A new probability takes 8 bits.
                if cost(probability) + updateCost(true) + 8 * 256 < cost(Int(values[index])) + updateCost(false) {
                    values[index] = UInt8(probability)
                    updates[index] = true
                }
            }
        }
        self.values = values
        self.updates = updates
    }

    /// Writes which probabilities differ from the default ones, section 13.4.
    func writeUpdates(to encoder: inout BoolEncoder) {
        for (index, probability) in VP8Tables.coefficientUpdateProbabilities.enumerated() {
            encoder.write(updates[index], probability: UInt32(probability))
            if updates[index] {
                encoder.write(Int(values[index]), count: 8)
            }
        }
    }
}
