import Testing

@testable import RasterWebPCore
@testable import RasterWebPDecoder
@testable import RasterWebPEncoder

/// The parts of the lossy encoder, each checked against the decoder or the specification.
@Suite("Lossy encoder parts")
struct LossyPartTests {
    @Test func boolEncoderRoundTrips() {
        for seed in 0..<200 as Range<UInt64> {
            var generator = SplitMix64(state: seed)
            let count = generator.next(below: 3000)
            // Small and large probabilities and long runs of ones make carries.
            let bias = [1, 128, 255][Int(seed % 3)]
            let booleans = (0..<count).map { _ in
                let probability = generator.next(below: 2) == 0 ? bias : 1 + generator.next(below: 255)
                return (bit: generator.next(below: 4) != 0, probability: UInt32(probability))
            }
            var encoder = BoolEncoder(appendingTo: [7, 255])
            for (bit, probability) in booleans {
                encoder.write(bit, probability: probability)
            }
            encoder.write(count, count: 12)
            encoder.writeOptional(-5, count: 7)
            let bytes = encoder.finish()

            #expect(bytes[..<2] == [7, 255])
            bytes.withElementSpan { input in
                var decoder = BoolDecoder(range: 2..<bytes.count)
                #expect(booleans.allSatisfy { decoder.read($0.probability, input) == $0.bit })
                #expect(decoder.readLiteral(12, input) == count)
                #expect(decoder.readOptionalSigned(7, input) == -5)
                #expect(!decoder.isPastEnd)
            }
        }
    }

    @Test func inverseTransformsMatchTheDecoder() {
        var generator = SplitMix64(state: 0x4443_54)
        for trial in 0..<2000 {
            let range = [40, 1000, 4000][trial % 3]
            var block = CoefficientBlock(repeating: 0)
            for index in 0..<16 {
                block[index] = Int16(generator.next(below: 2 * range) - range)
            }
            let prediction = Self.randomPixels(&generator)
            let expected = Self.decode(block, over: prediction)
            #expect(BlockTransforms.reconstruct(block, over: prediction) == expected)

            var coefficients = [Int16](repeating: 0, count: 256)
            for index in 0..<16 {
                coefficients[index] = block[index]
            }
            var scratch = [Int32](repeating: 0, count: 16)
            coefficients.withMutableElementSpan { coefficients in
                scratch.withMutableElementSpan { scratch in
                    VP8Transforms.inverseWalshHadamard(&coefficients, source: 0, scratch: &scratch)
                }
            }
            let averages = BlockTransforms.inverseWalshHadamard(block)
            #expect((0..<16).allSatisfy { averages[$0] == coefficients[$0 * 16] })
        }
    }

    @Test func forwardTransformsInvertTheInverseOnes() {
        var generator = SplitMix64(state: 0x4657_44)
        for _ in 0..<2000 {
            let source = Self.randomPixels(&generator)
            let prediction = Self.randomPixels(&generator)
            let coefficients = BlockTransforms.forwardDCT(source.residual(from: prediction))
            let result = BlockTransforms.reconstruct(coefficients, over: prediction)
            #expect((0..<16).allSatisfy { abs(Int(source[$0]) - Int(result[$0])) <= 1 })

            var averages = CoefficientBlock(repeating: 0)
            for index in 0..<16 {
                averages[index] = Int16(generator.next(below: 4080) - 2040)
            }
            let decoded = BlockTransforms.inverseWalshHadamard(BlockTransforms.forwardWalshHadamard(averages))
            #expect((0..<16).allSatisfy { abs(Int(averages[$0]) - Int(decoded[$0])) <= 1 })
        }
    }

    @Test func subblockPredictionMatchesTheDecoder() {
        var generator = SplitMix64(state: 0x5052_45)
        let stride = VP8Prediction.lumaStride
        for _ in 0..<500 {
            let work = (0..<(stride * 5)).map { _ in generator.byte() }
            let origin = stride + 1
            func above(_ offset: Int) -> PixelEdge {
                PixelEdge(work[offset + 1], work[offset + 2], work[offset + 3], work[offset + 4])
            }
            let edges = IntraPrediction.SubblockEdges(
                above: above(0),
                aboveRight: above(4),
                left: PixelEdge(work[stride], work[2 * stride], work[3 * stride], work[4 * stride]),
                corner: work[0]
            )
            for mode in 0..<IntraPrediction.subblockModeCount {
                var expected = work
                expected.withMutableElementSpan {
                    VP8Prediction.predictSubblock(UInt8(mode), in: &$0, origin: origin)
                }
                let actual = edges.prediction(mode)
                #expect(
                    (0..<16).allSatisfy { actual[$0] == expected[origin + $0 / 4 * stride + $0 % 4] },
                    "mode \(mode)"
                )
            }
        }
    }

    @Test(arguments: [16, 8])
    func macroblockPredictionMatchesTheDecoder(size: Int) {
        var generator = SplitMix64(state: UInt64(size))
        let stride = size == 16 ? VP8Prediction.lumaStride : VP8Prediction.chromaStride
        let origin = stride + 1
        let modes: [(MacroblockMode, LumaMode)] = [
            (.dc, .dc), (.vertical, .vertical), (.horizontal, .horizontal), (.trueMotion, .trueMotion),
        ]
        for trial in 0..<400 {
            let hasAbove = trial & 1 == 1
            let hasLeft = trial & 2 == 2
            let work = (0..<(stride * (size + 1))).map { _ in generator.byte() }
            let above = Array(work[1...size])
            let left = (0..<size).map { work[origin + $0 * stride - 1] }
            let average = IntraPrediction.average(
                aboveSum: hasAbove ? above.reduce(0) { $0 + Int($1) } : nil,
                leftSum: hasLeft ? left.reduce(0) { $0 + Int($1) } : nil,
                size: size
            )
            for (mode, decoderMode) in modes {
                var expected = work
                expected.withMutableElementSpan {
                    VP8Prediction.predictBlock(
                        decoderMode,
                        in: &$0,
                        origin: origin,
                        size: size,
                        stride: stride,
                        hasAbove: hasAbove,
                        hasLeft: hasLeft
                    )
                }
                for y in 0..<(size / 4) {
                    for x in 0..<(size / 4) {
                        let tile = IntraPrediction.macroblockTile(
                            mode,
                            above: PixelEdge(above[(4 * x)..<(4 * x + 4)]),
                            left: PixelEdge(left[(4 * y)..<(4 * y + 4)]),
                            corner: work[0],
                            average: average
                        )
                        let start = origin + 4 * y * stride + 4 * x
                        #expect((0..<16).allSatisfy { tile[$0] == expected[start + $0 / 4 * stride + $0 % 4] })
                    }
                }
            }
        }
    }

    @Test func codingOrderIsTheZigzagOfTheFormat() {
        var block = CoefficientBlock(repeating: 0)
        for index in 0..<16 {
            block[index] = Int16(index)
        }
        let coded = block.inCodingOrder
        #expect((0..<16).allSatisfy { Int(coded[$0]) == VP8Constants.zigzag[$0] })
        #expect(coded.inRasterOrder == block)
        #expect((0..<16).allSatisfy { TokenTree.band($0) == VP8Constants.coefficientBands[$0] })

        for count in 0...16 {
            var levels = CoefficientBlock(repeating: 0)
            if count > 0 {
                levels[count - 1] = -256
                levels[0] = 1
            }
            #expect(levels.significantCount == count)
        }
    }

    /// The bits that the encoder expects for a block are the ones that it writes.
    @Test func tokenCostsMatchTheWrittenBits() {
        let probabilities = VP8Tables.defaultCoefficientProbabilities
        let costs = TokenCosts(probabilities: probabilities)
        var generator = SplitMix64(state: 0x434F_5354)
        for trial in 0..<400 {
            // Levels up to 67 have exact costs.
            let blocks = (0..<25).map { block in
                var levels = CoefficientBlock(repeating: 0)
                for index in (block == 0 ? 0 : 1)..<16 where generator.next(below: 3) == 0 {
                    levels[index] = Int16(generator.next(below: [3, 135][trial % 2]) - [1, 67][trial % 2])
                }
                return levels
            }
            var store = MacroblockStore()
            store.append(lumaMode: .dc, subblockModes: nil, chromaMode: .dc, segment: 0, isEmpty: false)
            for (index, block) in blocks.enumerated() {
                store.appendLevels(block, first: 1...16 ~= index ? 1 : 0)
            }

            var written = 0
            BooleanCost.table.withElementSpan { table in
                store.levels.withElementSpan { levels in
                    var reader = MacroblockReader(columnCount: 1)
                    let modes = store.modes.withElementSpan { reader.nextModes($0) }
                    reader.visitLevels(of: modes, in: levels) { index, bit in
                        written += BooleanCost.cost(bit, probability: Int(probabilities[index]), table: table)
                    } extra: { probability, bit in
                        written += BooleanCost.cost(bit, probability: Int(probability), table: table)
                    }
                }
            }

            var expected = 0
            func isCoded(_ index: Int) -> Int { blocks[index].significantCount > 0 ? 1 : 0 }
            costs.table.withElementSpan { table in
                expected += TokenCosts.cost(
                    blocks[0],
                    type: 1,
                    first: 0,
                    context: TokenCosts.firstContext(0),
                    table: table
                )
                for block in 0..<16 {
                    let context =
                        (block < 4 ? 0 : isCoded(1 + block - 4)) + (block % 4 == 0 ? 0 : isCoded(1 + block - 1))
                    expected += TokenCosts.cost(
                        blocks[1 + block],
                        type: 0,
                        first: 1,
                        context: TokenCosts.firstContext(context),
                        table: table
                    )
                }
                for block in 0..<8 {
                    let context =
                        (block % 4 < 2 ? 0 : isCoded(17 + block - 2)) + (block % 2 == 0 ? 0 : isCoded(17 + block - 1))
                    expected += TokenCosts.cost(
                        blocks[17 + block],
                        type: 2,
                        first: 0,
                        context: TokenCosts.firstContext(context),
                        table: table
                    )
                }
            }
            #expect(written == expected)
        }
    }

    private static func randomPixels(_ generator: inout SplitMix64) -> PixelBlock {
        var block = PixelBlock(repeating: 0)
        for index in 0..<16 {
            block[index] = generator.byte()
        }
        return block
    }

    private static func decode(_ block: CoefficientBlock, over prediction: PixelBlock) -> PixelBlock {
        let coefficients = (0..<16).map { block[$0] }
        var pixels = (0..<16).map { prediction[$0] }
        coefficients.withElementSpan { coefficients in
            pixels.withMutableElementSpan {
                VP8Transforms.addInverseDCT(coefficients, source: 0, to: &$0, at: 0, stride: 4)
            }
        }
        return PixelBlock(pixels)
    }
}
